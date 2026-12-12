;;; egwalk_replay.el --- deterministic replay of a recorded delivery  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 57.  Section 53's delivery loop with
;; recording: at each batch publish (and at the end) the receiver
;; logs (APPLIED-COUNT . sha256-of-published-text).  A replay runs
;; the identical seeded delivery again from the same base and
;; must reproduce the recorded batch sequence exactly — the
;; deterministic-replay property time-travel debugging needs,
;; over the event log this bench already produces.
;;
;; Env: CRDT_LINES (default 600), CRDT_OPS (default 1000),
;;      CRDT_BATCH (default 200).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/egwalk_cfeed.el

;;; Code:

(require 'cl-lib)

(defvar egd--bad 0)
(defvar egd--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar egd--ops (string-to-number (or (getenv "CRDT_OPS") "1000")))
(defvar egd--batch (string-to-number (or (getenv "CRDT_BATCH") "200")))

(defun egd--item (id text l r lamport replica seq &optional seen)
  (vector id text l r lamport replica seq seen))

(defun egd--check (name expected actual)
  (unless (equal expected actual)
    (setq egd--bad (1+ egd--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egd--text-of (items)
  (apply #'concat (mapcar (lambda (it) (aref it 1)) items)))

(defun egd--precedes-p (y x)
  (or (equal (aref y 5) "base")
      (and (equal (aref y 5) (aref x 5)) (< (aref y 6) (aref x 6)))
      (member (aref y 0) (aref x 7))))

(defun egd--index-of (doc id)
  (cl-position id doc :key (lambda (it) (aref it 0)) :test #'equal))

(defun egd--walk-insert (doc op)
  "Insert OP into DOC (list with tombstones) by the section 48 scan.
Returns the new doc list.  OP's origins must already be in DOC
\(left origin \"START\" means before the first item)."
  (let* ((l-idx (or (egd--index-of doc (aref op 2))
                    (if (equal (aref op 2) "START") -1 nil)))
         (r-idx (or (egd--index-of doc (aref op 3)) (length doc)))
         (i (1+ l-idx))
         (done nil))
    (unless l-idx (error "egd: left origin missing %s" (aref op 2)))
    (while (and (not done) (< i (length doc))
                (not (equal (aref (nth i doc) 0) (aref op 3))))
      (let ((y (nth i doc)))
        (cond
         ((egd--precedes-p y op)
          (setq i (1+ i)))
         (t
          (let ((yr (or (egd--index-of doc (aref y 3)) (length doc))))
            (if (> yr r-idx)
                (setq i (1+ i))
              (setq done t)))))))
    (append (seq-take doc i) (cons op (seq-drop doc i)))))

(defun egd--merge (base-items ops)
  "Canonical-order walk over OPS (section 48).  Returns visible items."
  (let* ((sorted (sort (copy-sequence ops)
                       (lambda (a b)
                         (let ((la (aref a 4)) (lb (aref b 4)))
                           (cond ((/= la lb) (< la lb))
                                 ((not (equal (aref a 5) (aref b 5)))
                                  (string< (aref a 5) (aref b 5)))
                                 (t (< (aref a 6) (aref b 6))))))))
         (doc (append base-items nil))
         (deleted (make-hash-table :test #'equal)))
    (dolist (op sorted)
      (if (equal (aref op 0) ":del")
          (puthash (aref op 1) t deleted)
        (setq doc (egd--walk-insert doc op))))
    (seq-remove (lambda (it) (gethash (aref it 0) deleted)) doc)))

(defun egd--publish-diff-old (snap prev-items new-items)
  "Publish NEW-ITEMS over SNAP (text = PREV-ITEMS) via replace runs."
  (let* ((prev-v (vconcat prev-items))
         (new-v (vconcat new-items))
         (offsets nil)
         (off 0)
         (runs nil)
         (i 0) (j 0)
         (np (length prev-v)) (nm (length new-v))
         (prev-ids (make-hash-table :test #'equal))
         (new-ids (make-hash-table :test #'equal)))
    (dotimes (k np)
      (push off offsets)
      (setq off (+ off (length (aref (aref prev-v k) 1))))
      (puthash (aref (aref prev-v k) 0) k prev-ids))
    (setq offsets (nreverse offsets))
    (dotimes (k nm) (puthash (aref (aref new-v k) 0) k new-ids))
    (while (< j nm)
      (if (and (< i np)
               (equal (aref (aref prev-v i) 0) (aref (aref new-v j) 0)))
          (setq i (1+ i) j (1+ j))
        (let ((beg (if (< i np) (nth i offsets) off))
              (parts nil)
              (del-end nil))
          (while (and (< i np) (not (gethash (aref (aref prev-v i) 0) new-ids)))
            (setq del-end (nth i offsets)
                  i (1+ i)))
          (while (and (< j nm) (not (gethash (aref (aref new-v j) 0) prev-ids)))
            (push (aref (aref new-v j) 1) parts)
            (setq j (1+ j)))
          (let* ((end (if del-end
                          (+ del-end (length (aref (aref prev-v (1- i)) 1)))
                        beg))
                 (rep (apply #'concat (nreverse parts))))
            (push (vector beg end rep) runs)))))
    (when (< i np)
      (push (vector (nth i offsets) off "") runs))
    (let ((cur snap))
      (dolist (run runs)
        (setq cur (buffer-snapshot-replace cur (aref run 0) (aref run 1) (aref run 2))))
      (cons cur (length runs)))))

(defun egd--rand (state n)
  (setcar state (mod (+ (* (car state) 1103515245) 12345) 2147483648))
  (mod (car state) n))

(defun egd--gen (replica seed base-items)
  "Concurrent ops with right origins.  Returns (INSERTS DELETES)."
  (let ((view (copy-sequence base-items))
        (rng (list seed))
        (clock 0)
        (seq 0)
        (own nil)
        (dels nil))
    (dotimes (_ egd--ops)
      (let ((r (egd--rand rng 100)))
        (if (< r 80)
            (let* ((pos (egd--rand rng (1+ (length view))))
                   (l (if (> pos 0) (aref (aref view (1- pos)) 0) "START"))
                   (rr (if (< pos (length view)) (aref (aref view pos) 0) "END"))
                   (id (format "%s:%d" replica (setq seq (1+ seq))))
                   (it (egd--item id (format "%s-ins-%d\n" replica seq)
                                  l rr (setq clock (1+ clock)) replica seq)))
              (push it own)
              (setq view (vconcat (seq-take view pos) (vector it) (seq-drop view pos))))
          (when (> (length view) 0)
            (let* ((pos (egd--rand rng (length view)))
                   (victim (aref view pos)))
              (setq clock (1+ clock))
              (push (vector ":del" (aref victim 0) nil nil clock replica seq) dels)
              (setq view (vconcat (seq-take view pos) (seq-drop view (1+ pos)))))))))
    (list own dels)))

(defun egd--shuffle (list seed)
  (let* ((v (vconcat list))
         (rng (list seed))
         (n (length v)))
    (dotimes (k n)
      (let* ((i (- n 1 k))
             (j (egd--rand rng (1+ i)))
             (tmp (aref v i)))
        (aset v i (aref v j))
        (aset v j tmp)))
    (append v nil)))

(defun egd--deps-of (op)
  "Dependency ids for OP (insert: left+right origins; delete: target)."
  (if (equal (aref op 0) ":del")
      (list (aref op 1))
    (let ((l (aref op 2)) (r (aref op 3)) (out nil))
      (unless (equal l "START") (push l out))
      (unless (equal r "END") (push r out))
      out)))

(defun egd--publish-diff (snap prev-items new-items)
  "Publish NEW-ITEMS over SNAP (text = PREV-ITEMS) via replace runs.
Robust to reordering between successive merged orders: items are
consumed from a prev-remaining set; an out-of-order common item is
force-deleted at its old position and re-inserted at its new one.
Runs are collected ascending by base offset and applied descending."
  (let* ((prev-v (vconcat prev-items))
         (new-v (vconcat new-items))
         (offsets nil)
         (off 0)
         (runs nil)
         (i 0) (j 0)
         (np (length prev-v)) (nm (length new-v))
         (prev-rem (make-hash-table :test #'equal))
         (new-ids (make-hash-table :test #'equal))
         (run-beg nil) (run-end nil) (run-parts nil))
    (dotimes (k np)
      (push off offsets)
      (setq off (+ off (length (aref (aref prev-v k) 1))))
      (puthash (aref (aref prev-v k) 0) t prev-rem))
    (setq offsets (nreverse offsets))
    (dotimes (k nm) (puthash (aref (aref new-v k) 0) t new-ids))
    (cl-labels
        ((flush-run
          ()
          (when run-beg
            (push (vector run-beg (or run-end run-beg)
                          (apply #'concat (nreverse run-parts)))
                  runs)
            (setq run-beg nil run-end nil run-parts nil)))
         (delete-prev
          ()
          (unless run-beg (setq run-beg (nth i offsets)))
          (setq run-end (+ (nth i offsets) (length (aref (aref prev-v i) 1))))
          (remhash (aref (aref prev-v i) 0) prev-rem)
          (setq i (1+ i)))
         (insert-new
          ()
          (unless run-beg
            (setq run-beg (if (< i np) (nth i offsets) off)))
          (push (aref (aref new-v j) 1) run-parts)
          (setq j (1+ j))))
      (while (or (< i np) (< j nm))
        (cond
         ((and (< i np) (< j nm)
               (equal (aref (aref prev-v i) 0) (aref (aref new-v j) 0)))
          (flush-run)
          (remhash (aref (aref prev-v i) 0) prev-rem)
          (setq i (1+ i) j (1+ j)))
         ((and (< i np) (not (gethash (aref (aref prev-v i) 0) new-ids)))
          (delete-prev))
         ((and (< j nm) (not (gethash (aref (aref new-v j) 0) prev-rem)))
          (insert-new))
         ((< i np)
          (delete-prev))
         ((< j nm)
          (insert-new))))
      (flush-run))
    (let ((cur snap))
      (dolist (run runs)
        (setq cur (buffer-snapshot-replace cur (aref run 0) (aref run 1) (aref run 2))))
      (cons cur (length runs)))))

(defun egd--merge-indexed (base-items ops)
  "Canonical walk over an indexed sequence (section 50).  Returns visible items."
  (setq base-items (append base-items nil))
  (let* ((sorted (sort (copy-sequence ops)
                       (lambda (a b)
                         (let ((la (aref a 4)) (lb (aref b 4)))
                           (cond ((/= la lb) (< la lb))
                                 ((not (equal (aref a 5) (aref b 5)))
                                  (string< (aref a 5) (aref b 5)))
                                 (t (< (aref a 6) (aref b 6))))))))
         (cellmap (make-hash-table :test #'equal))
         (deleted (make-hash-table :test #'equal))
         (head nil)
         (tailcell nil))
    (dolist (it base-items)
      (let ((c (cons it nil)))
        (puthash (aref it 0) c cellmap)
        (if head (setcdr tailcell c) (setq head c))
        (setq tailcell c)))
    (dolist (op sorted)
      (if (equal (aref op 0) ":del")
          (puthash (aref op 1) t deleted)
        (let* ((lcell (gethash (aref op 2) cellmap))
               (rid (aref op 3))
               (cell lcell)
               (done nil))
          (unless lcell (error "egd: left origin missing %s" (aref op 2)))
          (while (and (not done) (cdr cell))
            (let* ((y (cadr cell))
                   (next (cdr cell)))
              (cond
               ((equal (aref y 0) rid)
                (setq done t))
               ((egd--precedes-p y op)
                (setq cell next))
               (t
                (let ((yr-id (aref y 3))
                      (verdict nil)
                      (walk next))
                  (when (equal yr-id rid)
                    (setq verdict 'stop))
                  (while (and walk (null verdict))
                    (let ((wid (aref (car walk) 0)))
                      (cond ((equal wid rid) (setq verdict 'skip))
                            ((equal wid yr-id) (setq verdict 'stop))
                            (t (setq walk (cdr walk))))))
                  (cond
                   ((eq verdict 'skip)
                    (setq cell next))
                   ((eq verdict 'stop)
                    (setq done t))
                   (t
                    (setq done t))))))))
          (let ((newcell (cons op (cdr cell))))
            (setcdr cell newcell)
            (puthash (aref op 0) newcell cellmap)))))
    (let ((out nil)
          (c head))
      (while c
        (unless (gethash (aref (car c) 0) deleted)
          (push (car c) out))
        (setq c (cdr c)))
      (nreverse out))))

(defun egd--canon-cmp (a b)
  (let ((la (aref a 4)) (lb (aref b 4)))
    (cond ((/= la lb) (< la lb))
          ((not (equal (aref a 5) (aref b 5)))
           (string< (aref a 5) (aref b 5)))
          (t (< (aref a 6) (aref b 6))))))

(defun egd--repair-insert (doc op)
  "Insert OP into DOC by re-walking its origin segment canonically.
The segment [left-origin, right-origin] is expanded until closed
under item origins (position hash for lookups), removed, and its
items plus OP are re-inserted in canonical order with the
section 48 scan into the prefix; the suffix is kept."
  (let* ((pos (make-hash-table :test #'equal))
         (cell doc)
         (k 0))
    (while cell
      (puthash (aref (car cell) 0) k pos)
      (setq cell (cdr cell) k (1+ k)))
    (let* ((li (if (equal (aref op 2) "START")
                   -1
                 (gethash (aref op 2) pos)))
           (ri (if (equal (aref op 3) "END")
                   (length doc)
                 (gethash (aref op 3) pos)))
           (lo li)
           (hi ri)
           (changed t))
      (unless li (error "egd: repair origin missing %s" (aref op 2)))
      (while changed
        (setq changed nil)
        (let ((kk lo))
          (while (< kk hi)
            (let* ((it (nth kk doc))
                   (o1 (if (equal (aref it 2) "START")
                           -1
                         (gethash (aref it 2) pos)))
                   (o2 (if (equal (aref it 3) "END")
                           (length doc)
                         (gethash (aref it 3) pos))))
              (when (and o1 (< o1 lo)) (setq lo o1 changed t))
              (when (and o2 (> o2 hi)) (setq hi o2 changed t))
              (setq kk (1+ kk))))))
      (let* ((prefix (seq-take doc (1+ lo)))
             (segment (seq-take (seq-drop doc (1+ lo)) (- hi lo 1)))
             (suffix (seq-drop doc hi))
             (sorted (sort (cons op segment) #'egd--canon-cmp))
             (cur prefix))
        (dolist (o sorted)
          (setq cur (egd--walk-insert cur o)))
        (append cur suffix)))))

(defun egd--run (base-snap base-items ops seed oneshot-text &optional record)
  "Deliver OPS shuffled by SEED with a waiter index; publish batches.
Also maintains a purely incremental doc (walk-insert in delivery
order) for comparison against the canonical result."
  (let* ((order-ops (egd--shuffle ops seed))
         (delivered (make-hash-table :test #'equal))
         (waiters (make-hash-table :test #'equal))
         (pool nil)          ; delivered insert items
         (del-ops nil)       ; delivered delete ops
         (applied-ids (make-hash-table :test #'equal))
         (buffered-once 0)
         (pending-count 0)
         (max-depth 0)
         (applied 0)
         (published-items base-items)
         (published-snap (buffer-snapshot-fork base-snap))
         (last-pub-applied 0)
         (runs-total 0)
         (inc-doc (append base-items nil))
         (inc-deleted (make-hash-table :test #'equal))
         (rec nil)
         (t0 (float-time)))
    (puthash "START" t delivered)
    (puthash "END" t delivered)
    (dotimes (k (length base-items))
      (puthash (aref (aref base-items k) 0) t delivered))
    (cl-labels
        ((apply-op
          (op)
          (unless (gethash op applied-ids)
            (puthash op t applied-ids)
            (setq applied (1+ applied))
            (let ((oid (if (equal (aref op 0) ":del") nil (aref op 0))))
              (if (equal (aref op 0) ":del")
                  (progn
                    (push op del-ops)
                    (puthash (aref op 1) t inc-deleted))
                (push op pool)
                (puthash (aref op 0) t delivered)
                ;; Segment-repair arm: smoke scale only (its closure
                ;; expansion is O(doc) hash builds per insert).
                (when (<= egd--ops 200)
                  (setq inc-doc (egd--repair-insert inc-doc op))))
              ;; wake waiters on this insert's id
              (when (and oid (gethash oid waiters))
                (let ((ws (gethash oid waiters)))
                  (remhash oid waiters)
                  (dolist (w ws)
                    (when (and (not (gethash w applied-ids))
                               (cl-every (lambda (d) (gethash d delivered))
                                         (egd--deps-of w)))
                      (setq pending-count (1- pending-count))
                      (apply-op w))))))))
         (arrive
          (op)
          (let ((missing (seq-remove (lambda (d) (gethash d delivered))
                                     (egd--deps-of op))))
            (if (null missing)
                (apply-op op)
              (setq buffered-once (1+ buffered-once)
                    pending-count (1+ pending-count)
                    max-depth (max max-depth pending-count))
              (dolist (d missing)
                (puthash d (cons op (gethash d waiters)) waiters))))))
      (dolist (op order-ops)
        (arrive op)
        (when (and (> egd--batch 0)
                   (>= applied (+ last-pub-applied egd--batch)))
          (let* ((merged (crdt--walk-merge-sorted (append base-items nil) (sort (copy-sequence (append pool del-ops)) #'egd--canon-cmp)))
                 (pub (egd--publish-diff published-snap published-items merged)))
            (setq published-snap (car pub)
                  last-pub-applied applied
                  runs-total (+ runs-total (cdr pub))
                  published-items merged)
            (when record
              (push (cons applied
                          (secure-hash 'sha256
                                       (buffer-snapshot-text published-snap)))
                    rec))))))
      (let* ((merged (crdt--walk-merge-sorted (append base-items nil) (sort (copy-sequence (append pool del-ops)) #'egd--canon-cmp)))
             (pub (egd--publish-diff published-snap published-items merged))
             (final-text (buffer-snapshot-text (car pub)))
             (inc-text (if (<= egd--ops 200)
                           (egd--text-of
                            (seq-remove (lambda (it) (gethash (aref it 0) inc-deleted))
                                        inc-doc))
                         "skipped"))
             (canonical oneshot-text))
        (when record
          (push (cons applied (secure-hash 'sha256 final-text)) rec))
        (egd--check (format "seed%d-final" seed) oneshot-text final-text)
        (egd--check (format "seed%d-merged" seed) oneshot-text
                    (egd--text-of merged))
        (when (<= egd--ops 200)
          (egd--check (format "seed%d-repair" seed) canonical inc-text))
        (princ (format (concat "CRDT|deliver|seed=%d|ops=%d|buffered=%d|"
                               "maxdepth=%d|pending=%d|deliver=%.2f|"
                               "publish-runs=%d|inc-equal=%S|bad=%d\n")
                       seed (length ops) buffered-once max-depth pending-count
                       (* 1000.0 (- (float-time) t0)) runs-total
                       (equal inc-text canonical) egd--bad))
        (nreverse rec))))

(defun egd--timing ()
  (let ((buf (get-buffer-create "egd-base")))
    (with-current-buffer buf
      (erase-buffer)
      (dotimes (ln egd--lines)
        (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                        ln (1+ ln) ln))))
    (let* ((base-snap (buffer-snapshot buf))
           (base-text (buffer-snapshot-text base-snap))
           (lines (butlast (split-string base-text "\n" nil)))
           (base-items nil))
      (dotimes (i (length lines))
        (push (egd--item (format "b%d" i) (concat (nth i lines) "\n")
                         (if (> i 0) (format "b%d" (1- i)) "START")
                         (if (< (1+ i) (length lines)) (format "b%d" (1+ i)) "END")
                         0 "base" i)
              base-items))
      (setq base-items (vconcat (nreverse base-items)))
      (let* ((ra (egd--gen "A" 12345 base-items))
             (rb (egd--gen "B" 987654321 base-items))
             (ops (append (car ra) (cadr ra) (car rb) (cadr rb)))
             (oneshot-text (egd--text-of (egd--merge base-items ops))))
        (dolist (seed '(111 222222 3333333))
          (let* ((r1 (egd--run base-snap base-items ops seed oneshot-text t))
                 (r2 (egd--run base-snap base-items ops seed oneshot-text t))
                 (match (equal r1 r2)))
            (egd--check (format "seed%d-replay" seed) t match)
            (princ (format "CRDT|replay|seed=%d|batches=%d|match=%S|bad=%d\n"
                           seed (length r1) match egd--bad))))
      (kill-buffer buf)))))

(egd--timing)
(princ (format "CRDT|done|bad=%d\n" egd--bad))
(kill-emacs (if (zerop egd--bad) 0 1))

;;; egwalk_deliver.el ends here
