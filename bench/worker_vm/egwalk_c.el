;;; egwalk_c.el --- C walk vs Elisp indexed walk  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 52.  Section 50's indexed walk reimplemented
;; as the C primitive `crdt--walk-merge-sorted' (buffer.c): same
;; canonical order (ops sorted by the caller), same scan rule,
;; id->cell hash in C.  The timing arm runs all three merges over
;; the same op set and checks the C result byte-identical to the
;; section 50 indexed walk.
;;
;; Env: CRDT_LINES (default 600), CRDT_OPS (default 1000).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/egwalk_c.el

;;; Code:

(require 'cl-lib)

(defvar egx--bad 0)
(defvar egx--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar egx--ops (string-to-number (or (getenv "CRDT_OPS") "1000")))

(defun egx--item (id text l r lamport replica seq &optional seen)
  (vector id text l r lamport replica seq seen))

(defun egx--check (name expected actual)
  (unless (equal expected actual)
    (setq egx--bad (1+ egx--bad))
    (princ (format "CRDT|FAIL|%s|expected=%S|actual=%S\n" name expected actual))))

(defun egx--text-of (items)
  (apply #'concat (mapcar (lambda (it) (aref it 1)) items)))

(defun egx--precedes-p (y x)
  (or (equal (aref y 5) "base")
      (and (equal (aref y 5) (aref x 5)) (< (aref y 6) (aref x 6)))
      (member (aref y 0) (aref x 7))))

(defun egx--id> (a b)
  (let ((ra (aref a 5)) (rb (aref b 5)))
    (if (equal ra rb)
        (> (aref a 6) (aref b 6))
      (string> ra rb))))

(defun egx--index-of (doc id)
  (cl-position id doc :key (lambda (it) (aref it 0)) :test #'equal))

(defun egx--scan-insert (doc op mode)
  "Insert OP into DOC (list) by the section 48 scan, variant MODE.
MODE: v1 break on equal right origins; v2 skip larger-id concurrent
items on ties; v3 skip smaller-id.  Returns new doc list."
  (let* ((l-idx (egx--index-of doc (aref op 2)))
         (r-idx (or (egx--index-of doc (aref op 3)) (length doc)))
         (i (1+ l-idx))
         (done nil))
    (unless l-idx (error "egx: left origin missing %s" (aref op 2)))
    (while (and (not done) (< i (length doc))
                (not (equal (aref (nth i doc) 0) (aref op 3))))
      (let ((y (nth i doc)))
        (cond
         ((egx--precedes-p y op)
          (setq i (1+ i)))
         (t
          (let ((yr (or (egx--index-of doc (aref y 3)) (length doc))))
            (cond
             ((> yr r-idx) (setq i (1+ i)))
             ((= yr r-idx)
              (cond ((eq mode 'v2) (if (egx--id> y op) (setq i (1+ i)) (setq done t)))
                    ((eq mode 'v3) (if (egx--id> op y) (setq i (1+ i)) (setq done t)))
                    (t (setq done t))))
             (t (setq done t))))))))
    (append (seq-take doc i) (cons op (seq-drop doc i)))))

(defun egx--merge-canonical (base-items ops mode)
  "Section 48 merge: canonical order + scan insert.  Returns visible."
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
        (setq doc (egx--scan-insert doc op mode))))
    (seq-remove (lambda (it) (gethash (aref it 0) deleted)) doc)))

(defun egx--apply-in-order (base-items ordered-ops mode)
  "Apply OPS in the given order (assumed causal) by scan insertion."
  (let ((doc (append base-items nil))
        (deleted (make-hash-table :test #'equal)))
    (dolist (op ordered-ops)
      (if (equal (aref op 0) ":del")
          (puthash (aref op 1) t deleted)
        (setq doc (egx--scan-insert doc op mode))))
    (seq-remove (lambda (it) (gethash (aref it 0) deleted)) doc)))

;; --- indexed merge: id->cell hash, pointer scans ---

(defun egx--merge-indexed (base-items ops)
  "Canonical walk over an indexed sequence.  Returns visible items.
Positions of right origins are compared by walking ahead from the
scan cell until one of the two origin items is met; the id->cell
hash makes finding the left origin O(1)."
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
          (unless lcell (error "egx: left origin missing %s" (aref op 2)))
          (while (and (not done) (cdr cell))
            (let* ((y (cadr cell))
                   (next (cdr cell)))
              (cond
               ((equal (aref y 0) rid)
                (setq done t))
               ((egx--precedes-p y op)
                (setq cell next))
               (t
                (let ((yr-id (aref y 3))
                      (verdict nil)
                      (walk next))
                  ;; walk ahead: first of yr-id / rid met decides;
                  ;; equal origins stop at once (section 48 V1)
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
                    ;; neither met: both origins are END (or beyond
                    ;; the tail): equal -> stop, matching section 48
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

;; --- convergence probe (S5 linear extensions) ---

(defun egx--base-chars (text)
  (let ((prev "START")
        (out nil)
        (n (length text)))
    (dotimes (i n)
      (push (egx--item (format "b%d" i) (substring text i (1+ i)) prev
                       (if (< (1+ i) n) (format "b%d" (1+ i)) "END")
                       0 "base" i)
            out)
      (setq prev (format "b%d" i)))
    (nreverse out)))

(defun egx--permutations (list)
  (if (null (cdr list))
      (list list)
    (let ((out nil))
      (dolist (x list)
        (dolist (rest (egx--permutations (delq x (copy-sequence list))))
          (push (cons x rest) out)))
      out)))

(defun egx--valid-order-p (ops)
  "True when seq-1 precedes seq within each replica."
  (let ((seen (make-hash-table :test #'equal))
        (ok t))
    (dolist (op ops)
      (when ok
        (let ((need (format "%s:%d" (aref op 5) (1- (aref op 6)))))
          (when (and (> (aref op 6) 1)
                     (not (gethash need seen)))
            (setq ok nil)))
        (puthash (aref op 0) t seen)))
    ok))

(defun egx--convergence-probe ()
  (let* ((base (egx--base-chars "AB"))
         (ops (list (egx--item "R1:1" "x" "b0" "b1" 1 "R1" 1)
                    (egx--item "R1:2" "y" "b0" "R1:1" 2 "R1" 2 (list "R1:1"))
                    (egx--item "R2:1" "p" "b0" "b1" 1 "R2" 1)
                    (egx--item "R2:2" "q" "b0" "R2:1" 2 "R2" 2 (list "R2:1"))))
         (canonical (egx--text-of (egx--merge-canonical base ops 'v1))))
    (dolist (mode '(v1 v2 v3))
      (let ((results (make-hash-table :test #'equal))
            (n-ext 0))
        (dolist (perm (egx--permutations ops))
          (when (egx--valid-order-p perm)
            (setq n-ext (1+ n-ext))
            (puthash (egx--text-of (egx--apply-in-order base perm mode)) t results)))
        (princ (format "CRDT|probe|mode=%s|extensions=%d|distinct=%d|%S|canonical=%s\n"
                       mode n-ext (hash-table-count results)
                       (let (acc)
                         (maphash (lambda (k _v) (push k acc)) results)
                         (sort acc #'string<))
                       canonical))))))

;; --- timing arm ---

(defun egx--rand (state n)
  (setcar state (mod (+ (* (car state) 1103515245) 12345) 2147483648))
  (mod (car state) n))

(defun egx--gen (replica seed base-items)
  (let ((view (copy-sequence base-items))
        (rng (list seed))
        (clock 0)
        (seq 0)
        (own nil))
    (dotimes (_ egx--ops)
      (let ((r (egx--rand rng 100)))
        (if (< r 80)
            (let* ((pos (egx--rand rng (1+ (length view))))
                   (l (if (> pos 0) (aref (aref view (1- pos)) 0) "START"))
                   (rr (if (< pos (length view)) (aref (aref view pos) 0) "END"))
                   (id (format "%s:%d" replica (setq seq (1+ seq))))
                   (it (egx--item id (format "%s-ins-%d\n" replica seq)
                                  l rr (setq clock (1+ clock)) replica seq)))
              (push it own)
              (setq view (vconcat (seq-take view pos) (vector it) (seq-drop view pos))))
          (when (> (length view) 0)
            (let* ((pos (egx--rand rng (length view)))
                   (victim (aref view pos)))
              (setq clock (1+ clock))
              (push (vector ":del" (aref victim 0) nil nil clock replica seq) own)
              (setq view (vconcat (seq-take view pos) (seq-drop view (1+ pos)))))))))
    own))

(defun egx--publish (base-snap base-items merged-items)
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

(defun egx--timing ()
  (let ((buf (get-buffer-create "egx-base")))
    (with-current-buffer buf
      (erase-buffer)
      (dotimes (ln egx--lines)
        (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                        ln (1+ ln) ln))))
    (let* ((base-snap (buffer-snapshot buf))
           (base-text (buffer-snapshot-text base-snap))
           (lines (butlast (split-string base-text "\n" nil)))
           (base-items nil))
      (dotimes (i (length lines))
        (push (egx--item (format "b%d" i) (concat (nth i lines) "\n")
                         (if (> i 0) (format "b%d" (1- i)) "START")
                         (if (< (1+ i) (length lines)) (format "b%d" (1+ i)) "END")
                         0 "base" i)
              base-items))
      (setq base-items (vconcat (nreverse base-items)))
      (let* ((ops (append (egx--gen "A" 12345 base-items)
                          (egx--gen "B" 987654321 base-items)))
             (t0 (float-time))
             (walked (egx--merge-canonical base-items ops 'v1))
             (walk-ms (* 1000.0 (- (float-time) t0)))
             (t0 (float-time))
             (indexed (egx--merge-indexed base-items ops))
             (idx-ms (* 1000.0 (- (float-time) t0)))
             (walked-text (egx--text-of walked))
             (indexed-text (egx--text-of indexed))
             (t0 (float-time))
             (c-merged (crdt--walk-merge-sorted
                        (append base-items nil)
                        (sort (copy-sequence ops)
                              (lambda (a b)
                                (let ((la (aref a 4)) (lb (aref b 4)))
                                  (cond ((/= la lb) (< la lb))
                                        ((not (equal (aref a 5) (aref b 5)))
                                         (string< (aref a 5) (aref b 5)))
                                        (t (< (aref a 6) (aref b 6)))))))))
             (c-ms (* 1000.0 (- (float-time) t0)))
             (c-text (egx--text-of c-merged))
             (pub (egx--publish base-snap base-items indexed))
             (published-text (buffer-snapshot-text (car pub))))
        (egx--check "indexed-equals-canonical" walked-text indexed-text)
        (egx--check "c-equals-indexed" indexed-text c-text)
        (egx--check "indexed-published-text" indexed-text published-text)
        (princ (format (concat "CRDT|indexed|lines=%d|ops=%d|merged-lines=%d|"
                               "walk=%.2f|indexed=%.2f|c=%.2f|publish=%.2f|bad=%d\n")
                       egx--lines (length ops) (length indexed)
                       walk-ms idx-ms c-ms (cdr pub) egx--bad)))
      (kill-buffer buf))))

(egx--convergence-probe)
(egx--timing)
(princ (format "CRDT|done|bad=%d\n" egx--bad))
(kill-emacs (if (zerop egx--bad) 0 1))

;;; egwalk_indexed.el ends here
