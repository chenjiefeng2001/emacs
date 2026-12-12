;;; egwalk_publish.el --- Eg-walker-style merge into a fork root  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 48.  Sections 46-47 merged by RGA sibling
;; order over left origins only.  This adds right origins, captured
;; at insert time (the first visible item to the right, or "END"),
;; and merges by walking events in canonical causal order
;; (lamport, replica, seq): an insert scans right from its left
;; origin, skipping items that causally precede it and concurrent
;; items whose right origin lies beyond its own (ties by id), and
;; stops at its right origin.  Deletes only mark; the published
;; fork root (section 45) carries no tombstones.
;;
;; Scenario S5 is the interleaving case sibling order gets wrong:
;; two replicas each insert two items at the same spot; RGA order
;; interleaves them, this walk keeps both blocks contiguous.
;;
;; Env: CRDT_LINES (default 600), CRDT_OPS (default 1000).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/egwalk_publish.el

;;; Code:

(require 'cl-lib)

(defvar egw--bad 0)
(defvar egw--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar egw--ops (string-to-number (or (getenv "CRDT_OPS") "1000")))

;; Item: [id text left-origin right-origin lamport replica seq seen-ids]
(defun egw--item (id text l r lamport replica seq &optional seen)
  (vector id text l r lamport replica seq seen))

(defun egw--check (name expected actual)
  (unless (equal expected actual)
    (setq egw--bad (1+ egw--bad))
    (princ (format "CRDT|FAIL|%s|expected=%S|actual=%S\n" name expected actual))))

(defun egw--text-of (items)
  (apply #'concat (mapcar (lambda (it) (aref it 1)) items)))

(defun egw--id> (a b)
  "True when item A's (replica,seq) exceeds item B's."
  (let ((ra (aref a 5)) (rb (aref b 5)))
    (if (equal ra rb)
        (> (aref a 6) (aref b 6))
      (string> ra rb))))

(defun egw--precedes-p (y x)
  "True when Y's insert is in X's causal past."
  (or (equal (aref y 5) "base")
      (and (equal (aref y 5) (aref x 5)) (< (aref y 6) (aref x 6)))
      (member (aref y 0) (aref x 7))))

(defun egw--index-of (doc id)
  (cl-position id doc :key (lambda (it) (aref it 0)) :test #'equal))

(defun egw--merge (base-items ops)
  "Walk OPS in canonical causal order over BASE-ITEMS.
OPS are insert items and [:del ID LAMPORT REPLICA SEQ] vectors.
Returns (VISIBLE-ITEMS . DOC-LIST-WITH-TOMBSTONES)."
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
        (let* ((l-idx (egw--index-of doc (aref op 2)))
               (r-idx (or (egw--index-of doc (aref op 3)) (length doc)))
               (i (1+ l-idx)))
          (unless l-idx (error "egw: left origin missing %s" (aref op 2)))
          (let ((done nil))
            (while (and (not done) (< i (length doc))
                        (not (equal (aref (nth i doc) 0) (aref op 3))))
              (let ((y (nth i doc)))
                (cond
                 ((egw--precedes-p y op)
                  (setq i (1+ i)))
                 (t
                  (let ((yr (or (egw--index-of doc (aref y 3)) (length doc))))
                    (if (> yr r-idx)
                        (setq i (1+ i))
                      (setq done t))))))))
          (setq doc (let ((head (seq-take doc i))
                          (tail (seq-drop doc i)))
                      (append head (cons op tail)))))))
    (cons (seq-remove (lambda (it) (gethash (aref it 0) deleted)) doc)
          doc)))

(defun egw--rga-order (base-items ops)
  "Section 46 sibling-rule order over the same ops, for contrast."
  (setq base-items (append base-items nil))
  (let ((children (make-hash-table :test #'equal))
        (stack nil)
        (out nil)
        (deleted (make-hash-table :test #'equal)))
    (dolist (op ops)
      (when (equal (aref op 0) ":del")
        (puthash (aref op 1) t deleted)))
    (dolist (it base-items)
      (puthash (aref it 2) (cons it (gethash (aref it 2) children)) children))
    (dolist (op ops)
      (unless (equal (aref op 0) ":del")
        (puthash (aref op 2) (cons op (gethash (aref op 2) children)) children)))
    (maphash (lambda (k v)
               (puthash k (sort v (lambda (a b)
                                    (cond ((/= (aref a 4) (aref b 4))
                                           (> (aref a 4) (aref b 4)))
                                          ((not (equal (aref a 5) (aref b 5)))
                                           (string> (aref a 5) (aref b 5)))
                                          (t (> (aref a 6) (aref b 6))))))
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

;; --- scenarios ---

(defun egw--base-chars (text)
  (let ((prev "START")
        (out nil)
        (n (length text)))
    (dotimes (i n)
      (push (egw--item (format "b%d" i) (substring text i (1+ i)) prev
                       (if (< (1+ i) n) (format "b%d" (1+ i)) "END")
                       0 "base" i)
            out)
      (setq prev (format "b%d" i)))
    (nreverse out)))

(defun egw--merged-text (base ops)
  (egw--text-of (car (egw--merge base ops))))

(defun egw--scenarios ()
  (let ((base (egw--base-chars "abcd")))
    ;; S1 concurrent inserts after a, same right origin b
    (egw--check "S1" "aYXbcd"
                (egw--merged-text base
                                  (list (egw--item "A1" "X" "b0" "b1" 1 "A" 1)
                                        (egw--item "B1" "Y" "b0" "b1" 1 "B" 1))))
    ;; S2 causal: B inserts after A's X, having seen it
    (egw--check "S2" "aXYbcd"
                (egw--merged-text base
                                  (list (egw--item "A1" "X" "b0" "b1" 1 "A" 1)
                                        (egw--item "B1" "Y" "A1" "b1" 2 "B" 1 (list "A1")))))
    ;; S3 delete b concurrent with insert after b
    (egw--check "S3" "aYcd"
                (egw--merged-text base
                                  (list (egw--item "B1" "Y" "b1" "b2" 1 "B" 1)
                                        (vector ":del" "b1" nil nil 1 "A" 1))))
    ;; S4 delete b,c; concurrent insert after c
    (egw--check "S4" "aXd"
                (egw--merged-text base
                                  (list (egw--item "B1" "X" "b2" "b3" 1 "B" 1)
                                        (vector ":del" "b1" nil nil 1 "A" 1)
                                        (vector ":del" "b2" nil nil 1 "A" 2))))
    ;; S5 interleaving: R1 inserts x then y at the same spot (each
    ;; new item between A and the previous one), R2 inserts p then
    ;; q likewise.  Sibling rule interleaves; the walk must keep
    ;; both blocks contiguous.
    (let* ((base5 (egw--base-chars "AB"))
           (ops (list (egw--item "R1:1" "x" "b0" "b1" 1 "R1" 1)
                      (egw--item "R1:2" "y" "b0" "R1:1" 2 "R1" 2 (list "R1:1"))
                      (egw--item "R2:1" "p" "b0" "b1" 1 "R2" 1)
                      (egw--item "R2:2" "q" "b0" "R2:1" 2 "R2" 2 (list "R2:1"))))
           (walked (egw--merged-text base5 ops))
           (rga (egw--text-of (egw--rga-order base5 ops))))
      (egw--check "S5-walk-exact" "AqpyxB" walked)
      (princ (format "CRDT|S5|rga=%s|walk=%s\n" rga walked)))))

;; --- timing arm ---

(defun egw--rand (state n)
  (setcar state (mod (+ (* (car state) 1103515245) 12345) 2147483648))
  (mod (car state) n))

(defun egw--gen (replica seed base-items)
  (let ((view (copy-sequence base-items))
        (rng (list seed))
        (clock 0)
        (seq 0)
        (own nil))
    (dotimes (_ egw--ops)
      (let ((r (egw--rand rng 100)))
        (if (< r 80)
            (let* ((pos (egw--rand rng (1+ (length view))))
                   (l (if (> pos 0) (aref (aref view (1- pos)) 0) "START"))
                   (rr (if (< pos (length view)) (aref (aref view pos) 0) "END"))
                   (id (format "%s:%d" replica (setq seq (1+ seq))))
                   (it (egw--item id (format "%s-ins-%d\n" replica seq)
                                  l rr (setq clock (1+ clock)) replica seq)))
              (push it own)
              (setq view (vconcat (seq-take view pos) (vector it) (seq-drop view pos))))
          (when (> (length view) 0)
            (let* ((pos (egw--rand rng (length view)))
                   (victim (aref view pos)))
              (setq clock (1+ clock))
              (push (vector ":del" (aref victim 0) nil nil clock replica seq) own)
              (setq view (vconcat (seq-take view pos) (seq-drop view (1+ pos)))))))))
    own))

(defun egw--publish (base-snap base-items merged-items)
  "Section 46 publish-diff runs over item sequences.  Returns (SNAP . MS)."
  (let* ((t0 (float-time))
         (prev-v (vconcat base-items))
         (new-v (vconcat merged-items))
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
    (let ((cur (buffer-snapshot-fork base-snap)))
      (dolist (run runs)
        (setq cur (buffer-snapshot-replace cur (aref run 0) (aref run 1) (aref run 2))))
      (cons cur (* 1000.0 (- (float-time) t0))))))

(defun egw--timing ()
  (let ((buf (get-buffer-create "egw-base")))
    (with-current-buffer buf
      (erase-buffer)
      (dotimes (ln egw--lines)
        (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                        ln (1+ ln) ln))))
    (let* ((base-snap (buffer-snapshot buf))
           (base-text (buffer-snapshot-text base-snap))
           (base-items nil)
           (lines (butlast (split-string base-text "\n" nil))))
      (dotimes (i (length lines))
        (push (egw--item (format "b%d" i) (concat (nth i lines) "\n")
                         (if (> i 0) (format "b%d" (1- i)) "START")
                         (if (< (1+ i) (length lines)) (format "b%d" (1+ i)) "END")
                         0 "base" i)
              base-items))
      (setq base-items (vconcat (nreverse base-items)))
      (let* ((ops (append (egw--gen "A" 12345 base-items)
                          (egw--gen "B" 987654321 base-items)))
             (t0 (float-time))
             (merged (car (egw--merge base-items ops)))
             (merge-ms (* 1000.0 (- (float-time) t0)))
             (t0 (float-time))
             (rga (egw--rga-order base-items ops))
             (rga-ms (* 1000.0 (- (float-time) t0)))
             (merged-text (egw--text-of merged))
             (rga-text (egw--text-of rga))
             (pub (egw--publish base-snap base-items merged))
             (published-text (buffer-snapshot-text (car pub)))
             (hunks (buffer-snapshot-diff-hunks base-snap (car pub) 100000)))
        (egw--check "timing-published-text" merged-text published-text)
        (princ (format (concat "CRDT|egwalk|lines=%d|ops=%d|merged-lines=%d|"
                               "walk=%.2f|rga=%.2f|publish=%.2f|hunks=%d|"
                               "same-as-rga=%S|bad=%d\n")
                       egw--lines (length ops) (length merged)
                       merge-ms rga-ms (cdr pub) (length hunks)
                       (equal merged-text rga-text) egw--bad)))
      (kill-buffer buf))))

(egw--scenarios)
(egw--timing)
(princ (format "CRDT|done|bad=%d\n" egw--bad))
(kill-emacs (if (zerop egw--bad) 0 1))

;;; egwalk_publish.el ends here
