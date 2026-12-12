;;; crdt_deliver.el --- causal delivery, buffering, incremental publish  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 47.  Section 46 merged whole op-logs exchanged
;; at once.  Here a receiver gets the union log in shuffled order,
;; buffers ops whose causal dependencies have not arrived yet
;; (insert needs its left-origin item; delete needs its target),
;; and incrementally publishes each merged prefix into a fork root
;; (section 45) as batches land.  Convergence check: the final
;; published text must equal the one-shot merge of the full op set
;; (section 46's order function), for several delivery shuffles.
;;
;; Merge order is section 46's RGA sibling rule, reused verbatim.
;; Eg-walker's left+right-origin event-graph traversal is not
;; implemented here (section 46.4); ops still carry only left
;; origins, which is exactly what this delivery layer needs.
;;
;; Env: CRDT_LINES (base lines, default 600), CRDT_OPS (ops per
;; replica, default 1000), CRDT_BATCH (delivered ops per publish
;; batch, default 200).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/crdt_deliver.el

;;; Code:

(require 'cl-lib)

(defvar crdt--bad 0)
(defvar crdt--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar crdt--ops (string-to-number (or (getenv "CRDT_OPS") "1000")))
(defvar crdt--batch (string-to-number (or (getenv "CRDT_BATCH") "200")))

(defun crdt--item (id text origin lamport replica seq)
  (vector id text origin lamport replica seq))

(defun crdt--check (name expected actual)
  (unless (equal expected actual)
    (setq crdt--bad (1+ crdt--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun crdt--order (items deleted)
  "Section 46 order: left-origin DFS, siblings descending."
  (let ((children (make-hash-table :test #'equal))
        (stack nil)
        (out nil))
    (dolist (it items)
      (puthash (aref it 2) (cons it (gethash (aref it 2) children)) children))
    (maphash (lambda (k v)
               (puthash k (sort v (lambda (a b)
                                    (cond ((/= (aref a 3) (aref b 3))
                                           (> (aref a 3) (aref b 3)))
                                          ((not (equal (aref a 4) (aref b 4)))
                                           (string> (aref a 4) (aref b 4)))
                                          (t (> (aref a 5) (aref b 5))))))
                      children))
             children)
    (setq stack (reverse (gethash "START" children)))
    (while stack
      (let ((it (pop stack)))
        (unless (gethash (aref it 0) deleted)
          (push it out))
        (dolist (ch (reverse (gethash (aref it 0) children)))
          (push ch stack))))
    (nreverse out)))

(defun crdt--text-of (items)
  (apply #'concat (mapcar (lambda (it) (aref it 1)) items)))

(defun crdt--rand (state n)
  (setcar state (mod (+ (* (car state) 1103515245) 12345) 2147483648))
  (mod (car state) n))

(defun crdt--gen-replica (replica seed base-items)
  "Generate CRDT_OPS ops; return (INSERT-ITEMS DELETE-OPS).
Delete ops are vectors [:del ID].  Insert deps are left origins."
  (let ((view (copy-sequence base-items))
        (rng (list seed))
        (clock 0)
        (seq 0)
        (own nil)
        (dels nil))
    (dotimes (_ crdt--ops)
      (let ((r (crdt--rand rng 100)))
        (if (< r 80)
            (let* ((pos (crdt--rand rng (1+ (length view))))
                   (origin (if (> pos 0)
                               (aref (aref view (1- pos)) 0)
                             "START"))
                   (id (format "%s:%d" replica (setq seq (1+ seq))))
                   (it (crdt--item id (format "%s-ins-%d\n" replica seq)
                                   origin (setq clock (1+ clock)) replica seq)))
              (setq own (cons it own))
              (setq view (vconcat (seq-take view pos) (vector it) (seq-drop view pos))))
          (when (> (length view) 0)
            (let* ((pos (crdt--rand rng (length view)))
                   (victim (aref view pos)))
              (setq clock (1+ clock))
              (push (vector ":del" (aref victim 0)) dels)
              (setq view (vconcat (seq-take view pos) (seq-drop view (1+ pos)))))))))
    (list own dels)))

(defun crdt--shuffle (list seed)
  "Fisher-Yates shuffle of LIST (a fresh list) with a seeded LCG."
  (let* ((v (vconcat list))
         (rng (list seed))
         (n (length v)))
    (dotimes (k n)
      (let* ((i (- n 1 k))
             (j (crdt--rand rng (1+ i)))
             (tmp (aref v i)))
        (aset v i (aref v j))
        (aset v j tmp)))
    (append v nil)))

(defun crdt--op-deps-met-p (op delivered)
  (if (equal (aref op 0) ":del")
      (gethash (aref op 1) delivered)
    (let ((origin (aref op 2)))
      (or (equal origin "START") (gethash origin delivered)))))

(defun crdt--apply-op (op delivered-items deleted)
  (if (equal (aref op 0) ":del")
      (puthash (aref op 1) t deleted)
    (puthash (aref op 0) op delivered-items)))

(defun crdt--publish-diff (snap prev-items new-items)
  "Publish NEW-ITEMS over SNAP (whose text is PREV-ITEMS) via runs.
Returns (SNAPSHOT . NRUNS).  Common items keep relative order."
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

(defun crdt--run-delivery (base-snap base-items ops seed)
  "Deliver OPS shuffled by SEED; return stats plist and final text check.
Publishes in batches of CRDT_BATCH delivered ops into a fork root."
  (let* ((order-ops (crdt--shuffle ops seed))
         (delivered (make-hash-table :test #'equal))
         (items (make-hash-table :test #'equal))
         (deleted (make-hash-table :test #'equal))
         (pending nil)
         (buffered-once 0)
         (max-depth 0)
         (applied 0)
         (published-items base-items)
         (published-snap (buffer-snapshot-fork base-snap))
         (last-pub-applied 0)
         (publish-ms 0.0)
         (runs-total 0)
         (t0 (float-time)))
    (dotimes (k (length base-items))
      (puthash (aref (aref base-items k) 0) (aref base-items k) delivered)
      (puthash (aref (aref base-items k) 0) (aref base-items k) items))
    (dolist (op order-ops)
      (if (crdt--op-deps-met-p op delivered)
          (progn
            (crdt--apply-op op items deleted)
            (puthash (if (equal (aref op 0) ":del") (aref op 1) (aref op 0)) t delivered)
            (setq applied (1+ applied))
            ;; drain buffered ops whose deps just landed
            (let ((progress t))
              (while progress
                (setq progress nil)
                (let ((rest nil))
                  (dolist (p pending)
                    (if (crdt--op-deps-met-p p delivered)
                        (progn
                          (crdt--apply-op p items deleted)
                          (puthash (if (equal (aref p 0) ":del") (aref p 1) (aref p 0)) t delivered)
                          (setq applied (1+ applied)
                                progress t))
                      (push p rest)))
                  (setq pending (nreverse rest))))))
        (push op pending)
        (setq buffered-once (1+ buffered-once)
              max-depth (max max-depth (length pending))))
      (when (and (> crdt--batch 0)
                 (>= applied (+ last-pub-applied crdt--batch)))
        (let* ((merged (crdt--order (let (acc)
                                      (maphash (lambda (_k v) (push v acc)) items)
                                      acc)
                                    deleted))
               (pub (crdt--publish-diff published-snap published-items merged)))
          (setq published-snap (car pub)
                last-pub-applied applied
                runs-total (+ runs-total (cdr pub))
                published-items merged))))
    (let* ((merged (crdt--order (let (acc)
                                  (maphash (lambda (_k v) (push v acc)) items)
                                  acc)
                                deleted))
           (t1 (float-time))
           (pub (crdt--publish-diff published-snap published-items merged))
           (final-text (buffer-snapshot-text (car pub))))
      (list :applied applied
            :pending-left (length pending)
            :buffered-once buffered-once
            :max-depth max-depth
            :deliver-ms (* 1000.0 (- t1 t0))
            :runs runs-total
            :final-text final-text
            :merged-text (crdt--text-of merged)))))

(defun crdt--timing ()
  (let ((buf (get-buffer-create "crdt-deliver-base")))
    (with-current-buffer buf
      (erase-buffer)
      (dotimes (ln crdt--lines)
        (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                        ln (1+ ln) ln))))
    (let* ((base-snap (buffer-snapshot buf))
           (base-text (buffer-snapshot-text base-snap))
           (base-items nil)
           (prev "START"))
      (let ((lines (butlast (split-string base-text "\n" nil))))
        (dotimes (i (length lines))
          (let* ((id (format "b%d" i))
                 (txt (concat (nth i lines) "\n")))
            (push (crdt--item id txt prev 0 "base" i) base-items)
            (setq prev id)))
        (setq base-items (vconcat (nreverse base-items))))
      (let* ((ra (crdt--gen-replica "A" 12345 base-items))
             (rb (crdt--gen-replica "B" 987654321 base-items))
             (ops (append (car ra) (cadr ra) (car rb) (cadr rb)))
             (all-items (append base-items (car ra) (car rb)))
             (deleted1 (make-hash-table :test #'equal))
             (t0 (float-time))
             (oneshot (crdt--order all-items (progn
                                               (dolist (d (append (cadr ra) (cadr rb)))
                                                 (puthash (aref d 1) t deleted1))
                                               deleted1)))
             (oneshot-text (crdt--text-of oneshot))
             (gen-ms (* 1000.0 (- (float-time) t0))))
        (dolist (seed '(111 222222 3333333))
          (let ((r (crdt--run-delivery base-snap base-items ops seed)))
            (crdt--check (format "seed%d-final" seed)
                         oneshot-text (plist-get r :final-text))
            (crdt--check (format "seed%d-merged" seed)
                         oneshot-text (plist-get r :merged-text))
            (crdt--check (format "seed%d-drained" seed)
                         0 (plist-get r :pending-left))
            (princ (format (concat "CRDT|deliver|seed=%d|ops=%d|buffered=%d|"
                                   "maxdepth=%d|deliver=%.2f|publish-runs=%d|gen=%.2f|bad=%d\n")
                           seed (length ops) (plist-get r :buffered-once)
                           (plist-get r :max-depth) (plist-get r :deliver-ms)
                           (plist-get r :runs) gen-ms crdt--bad)))))
      (kill-buffer buf))))

(crdt--timing)
(princ (format "CRDT|done|bad=%d\n" crdt--bad))
(kill-emacs (if (zerop crdt--bad) 0 1))

;;; crdt_deliver.el ends here
