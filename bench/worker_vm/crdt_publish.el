;;; crdt_publish.el --- causal op-log merge published into a fork root  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 46.  Two replicas start from the same
;; published base snapshot, edit concurrently as causal op-logs
;; (insert with left-origin item id + Lamport clock, delete by item
;; id), then merge deterministically and publish the result into a
;; fork of the base root with `buffer-snapshot-replace' (section 45).
;; The hot local path stays a plain rope: tombstones live only in
;; the op-log, never in the published snapshot.
;;
;; Merge order: items form a tree by left-origin; children of one
;; origin are visited in descending (lamport, replica, seq) order
;; (RGA sibling rule), depth-first, skipping deleted items but
;; still traversing their children.  The result is a pure function
;; of the op set, so replicas converge by construction; the arms
;; below check the semantics against hand-computed outcomes and
;; determinism under log permutation.  Eg-walker's left+right
;; origin event-graph traversal is the refinement this omits.
;;
;; Env: CRDT_LINES (base lines, default 600), CRDT_OPS (ops per
;; replica in the timing arm, default 1000).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/crdt_publish.el

;;; Code:

(require 'cl-lib)

(defvar crdt--bad 0)

(defun crdt--item (id text origin lamport replica seq)
  (vector id text origin lamport replica seq))

(defun crdt--check (name expected actual)
  (unless (equal expected actual)
    (setq crdt--bad (1+ crdt--bad))
    (princ (format "CRDT|FAIL|%s|expected=%S|actual=%S\n" name expected actual))))

(defun crdt--order (items deleted)
  "Order ITEMS by left-origin DFS; DELETED is a hash set of ids.
Returns the non-deleted items in merged sequence order."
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

(defun crdt--base-items (text)
  "Char items for TEXT: id b<i>, origin chain, lamport 0, replica \"base\"."
  (let ((prev "START")
        (out nil))
    (dotimes (i (length text))
      (let ((id (format "b%d" i)))
        (push (crdt--item id (substring text i (1+ i)) prev 0 "base" i) out)
        (setq prev id)))
    (nreverse out)))

;; --- semantic scenarios (char level) ---

(defun crdt--scenarios ()
  (let ((base (crdt--base-items "abcd")))
    ;; S1: concurrent inserts after the same origin; sibling order
    ;; is descending (lamport, replica): B's Y before A's X.
    (let* ((a (crdt--item "A1" "X" "b0" 1 "A" 1))
           (b (crdt--item "B1" "Y" "b0" 1 "B" 1))
           (m (crdt--order (append base (list a b)) (make-hash-table :test #'equal))))
      (crdt--check "S1-concurrent-same-origin" "aYXbcd" (crdt--text-of m)))
    ;; S2: causal chain: B inserts after A's X (which it has seen).
    (let* ((a (crdt--item "A1" "X" "b0" 1 "A" 1))
           (b (crdt--item "B1" "Y" "A1" 2 "B" 1))
           (m (crdt--order (append base (list a b)) (make-hash-table :test #'equal))))
      (crdt--check "S2-causal-chain" "aXYbcd" (crdt--text-of m)))
    ;; S3: delete b concurrently with insert after b: the insert
    ;; (child of the deleted item) still appears in its subtree.
    (let* ((del (make-hash-table :test #'equal))
           (b (crdt--item "B1" "Y" "b1" 1 "B" 1)))
      (puthash "b1" t del)
      (crdt--check "S3-insert-under-deleted" "aYcd"
                   (crdt--text-of (crdt--order (append base (list b)) del))))
    ;; S4: delete b and c; concurrent insert after c still appears.
    (let* ((del (make-hash-table :test #'equal))
           (b (crdt--item "B1" "X" "b2" 1 "B" 1)))
      (puthash "b1" t del)
      (puthash "b2" t del)
      (crdt--check "S4-insert-under-deleted2" "aXd"
                   (crdt--text-of (crdt--order (append base (list b)) del))))))

;; --- timing arm (line level) ---

(defvar crdt--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar crdt--ops (string-to-number (or (getenv "CRDT_OPS") "1000")))

(defun crdt--rand (state n)
  "Advance STATE (a one-element cell) and return a number in [0,N)."
  (setcar state (mod (+ (* (car state) 1103515245) 12345) 2147483648))
  (mod (car state) n))

(defun crdt--gen-replica (replica seed base-items line-texts)
  "Generate CRDT_OPS concurrent ops from the base view.
Returns (ITEMS DELETED) for this replica's own inserts/deletes."
  (let ((view (copy-sequence base-items))
        (texts (copy-sequence line-texts))
        (rng (list seed))
        (clock 0)
        (seq 0)
        (own nil)
        (deleted (make-hash-table :test #'equal)))
    (dotimes (_ crdt--ops)
      (let ((r (crdt--rand rng 100)))
        (if (< r 80)
            ;; insert a fresh line at a random position
            (let* ((pos (crdt--rand rng (1+ (length view))))
                   (origin (if (> pos 0)
                               (aref (aref view (1- pos)) 0)
                             "START"))
                   (id (format "%s:%d" replica (setq seq (1+ seq))))
                   (it (crdt--item id (format "%s-ins-%d\n" replica seq)
                                   origin (setq clock (1+ clock)) replica seq)))
              (setq own (cons it own))
              (setq view (vconcat (seq-take view pos) (vector it) (seq-drop view pos)))
              (setq texts (vconcat (seq-take texts pos) (vector (aref it 1)) (seq-drop texts pos))))
          ;; delete a random view item (not one we inserted this round is fine too)
          (when (> (length view) 0)
            (let* ((pos (crdt--rand rng (length view)))
                   (victim (aref view pos)))
              (setq clock (1+ clock))
              (puthash (aref victim 0) t deleted)
              (setq view (vconcat (seq-take view pos) (seq-drop view (1+ pos))))
              (setq texts (vconcat (seq-take texts pos) (seq-drop texts (1+ pos)))))))))
    (list own deleted)))

(defun crdt--publish (base-snap base-items merged-items)
  "Publish MERGED-ITEMS into a fork of BASE-SNAP via replace runs.
Returns (SNAPSHOT . MS).  Runs are maximal contiguous insert/delete
runs between base and merged item sequences, applied descending."
  (setq merged-items (vconcat merged-items))
  (let* ((t0 (float-time))
         (base-offsets nil)
         (off 0)
         (runs nil))
    (dotimes (k (length base-items))
      (push off base-offsets)
      (setq off (+ off (length (aref (aref base-items k) 1)))))
    (setq base-offsets (nreverse base-offsets))
    (let ((i 0) (j 0)
          (nb (length base-items)) (nm (length merged-items))
          (base-ids (make-hash-table :test #'equal))
          (merged-ids (make-hash-table :test #'equal)))
      (dotimes (k nb) (puthash (aref (aref base-items k) 0) k base-ids))
      (dotimes (k nm) (puthash (aref (aref merged-items k) 0) k merged-ids))
      (while (< j nm)
        (if (and (< i nb)
                 (equal (aref (aref base-items i) 0) (aref (aref merged-items j) 0)))
            (setq i (1+ i) j (1+ j))
          (let ((beg (if (< i nb) (nth i base-offsets) off))
                (parts nil)
                (del-end nil))
            (while (and (< i nb) (not (gethash (aref (aref base-items i) 0) merged-ids)))
              (setq del-end (nth i base-offsets)
                    i (1+ i)))
            (while (and (< j nm) (not (gethash (aref (aref merged-items j) 0) base-ids)))
              (push (aref (aref merged-items j) 1) parts)
              (setq j (1+ j)))
            (let* ((end (if del-end
                            (+ del-end (length (aref (aref base-items (1- i)) 1)))
                          beg))
                   (rep (apply #'concat (nreverse parts))))
              (push (vector beg end rep) runs)))))
      ;; Trailing deletions after the merged sequence ends.
      (when (< i nb)
        (push (vector (nth i base-offsets) off "") runs))
      (let ((cur (buffer-snapshot-fork base-snap))
            (total-chars off))
        (dolist (run runs)
          (setq cur (buffer-snapshot-replace cur (aref run 0) (aref run 1) (aref run 2))))
        (cons cur (* 1000.0 (- (float-time) t0)))))))

(defun crdt--timing ()
  (let* ((buf (get-buffer-create "crdt-base")))
    (with-current-buffer buf
      (erase-buffer)
      (dotimes (ln crdt--lines)
        (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                        ln (1+ ln) ln))))
    (let* ((base-snap (buffer-snapshot buf))
           (base-text (buffer-snapshot-text base-snap))
           (base-items nil)
           (prev "START")
           (line-texts nil))
      (let ((lines (split-string base-text "\n" nil)))
        ;; keep trailing newline on every line item except handle last empty
        (setq lines (butlast lines))
        (dotimes (i (length lines))
          (let* ((id (format "b%d" i))
                 (txt (concat (nth i lines) "\n")))
            (push (crdt--item id txt prev 0 "base" i) base-items)
            (push txt line-texts)
            (setq prev id)))
        (setq base-items (vconcat (nreverse base-items))
              line-texts (vconcat (nreverse line-texts))))
      (let* ((ra (crdt--gen-replica "A" 12345 base-items line-texts))
             (rb (crdt--gen-replica "B" 987654321 base-items line-texts))
             (all-items (append base-items (car ra) (car rb)))
             (deleted (make-hash-table :test #'equal)))
        (maphash (lambda (k _v) (puthash k t deleted)) (nth 1 ra))
        (maphash (lambda (k _v) (puthash k t deleted)) (nth 1 rb))
        (let* ((t0 (float-time))
               (merged (crdt--order all-items deleted))
               (merge-ms (* 1000.0 (- (float-time) t0)))
               (t0 (float-time))
               (merged-swap (crdt--order (append base-items (car rb) (car ra)) deleted))
               (swap-ms (* 1000.0 (- (float-time) t0)))
               (merged-text (crdt--text-of merged))
               (pub (crdt--publish base-snap base-items merged))
               (published (car pub))
               (pub-text (buffer-snapshot-text published))
               (hunks (buffer-snapshot-diff-hunks base-snap published 100000))
               (converged (equal merged-text (crdt--text-of merged-swap))))
          (crdt--check "timing-converged" t converged)
          (crdt--check "timing-published-text" merged-text pub-text)
          (princ (format (concat "CRDT|timing|lines=%d|ops=%d|items=%d|merged-lines=%d|"
                                 "merge=%.2f|swap=%.2f|publish=%.2f|hunks=%d|bad=%d\n")
                         crdt--lines crdt--ops (length all-items) (length merged)
                         merge-ms swap-ms (cdr pub) (length hunks) crdt--bad))))
      (kill-buffer buf))))

(crdt--scenarios)
(crdt--timing)
(princ (format "CRDT|done|bad=%d\n" crdt--bad))
(kill-emacs (if (zerop crdt--bad) 0 1))

;;; crdt_publish.el ends here
