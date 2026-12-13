;;; egwalk_hybrid.el --- paper framework + section 48 scan  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 65.  Hybrid probe (section 64.1 option 3):
;; section 63's reference retreat/advance framework, but insert
;; placement uses the section 48 scan (adapted: precedes by
;; parent-version counts, right-origin positions by item index,
;; scan over the full record list) instead of Fugue integrate.
;; Question: order-independent convergence, and if so, does it
;; reproduce the section 48 canonical result (AqpyxB on S5)?
;;
;; Paper ops: [AGENT SEQ PARENTS TYPE POS TEXT], PARENTS is an
;; alist (AGENT . COUNT) of per-agent op counts (version vector);
;; TYPE is ins or del; POS indexes the preparatory document.
;; Base items are preloaded records (agent "base").
;;
;; Checks: S5 under all causal extensions must give the reference
;; result AyxqpB (measured with the TypeScript reference, all six
;; orders); the README concurrent-insert example must give AB;
;; randomized two-chain workloads must give one text under every
;; topological traversal order, and the text is compared against
;; the section 48 canonical merge on origin-form equivalents.
;;
;; Env: CRDT_LINES (default 600), CRDT_OPS (default 1000).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/egwalk_egref.el

;;; Code:

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar egr--ops (string-to-number (or (getenv "CRDT_OPS") "1000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s|expected=%S|actual=%S\n" name expected actual))))

;; --- records: [ID TEXT ORIGIN-LEFT RIGHT-PARENT CUR END] ---
;; ID is (AGENT . SEQ).  CUR: -1 not-yet-inserted, 0 inserted,
;; >=1 delete count.  END: 0 inserted, 1 deleted.

(defun egr--record (id text oleft rparent cur end &optional genr)
  (vector id text oleft rparent cur end genr))

(defun egr--width (state)
  (if (= state 0) 1 0))

(defun egr--lv-cmp (a b)
  "Reference rawVersionCmp on (AGENT . SEQ) ids."
  (cond ((string< (car a) (car b)) -1)
        ((string> (car a) (car b)) 1)
        (t (- (cdr a) (cdr b)))))

;; Context vector: [ITEMS-VECTOR RECORDS-HASH DELTARGETS-HASH IDX-HASH]
(defun egr--ctx (base-records)
  ;; Records are mutated by apply/advance/retreat, so copy each
  ;; record vector: traverses must not share them.
  (let ((items (vconcat (mapcar #'copy-sequence base-records)))
        (recs (make-hash-table :test #'equal))
        (idxh (make-hash-table :test #'equal))
        (i 0))
    (dolist (r (append items nil))
      (puthash (aref r 0) r recs)
      (puthash (aref r 0) i idxh)
      (setq i (1+ i)))
    (vector items recs (make-hash-table :test #'equal) idxh)))

(defun egr--items (ctx) (aref ctx 0))
(defun egr--recs (ctx) (aref ctx 1))
(defun egr--deltargets (ctx) (aref ctx 2))
(defun egr--idxh (ctx) (aref ctx 3))

(defun egr--find-idx (ctx id)
  (or (gethash id (egr--idxh ctx))
      (error "egr: item id missing %S" id)))

(defun egr--splice-in (ctx idx rec)
  (let* ((items (egr--items ctx))
         (new-items (vconcat (seq-take items idx) (vector rec)
                             (seq-drop items idx)))
         (n (length new-items)))
    (aset ctx 0 new-items)
    (let ((j idx))
      (while (< j n)
        (puthash (aref (aref new-items j) 0) j (egr--idxh ctx))
        (setq j (1+ j))))))

(defun egr--find-by-cur-pos (ctx target)
  "Return (IDX . ENDPOS) for prepare position TARGET (reference
findByCurPos: count CUR-inserted widths)."
  (let ((items (egr--items ctx))
        (cur 0) (endpos 0) (i 0) (n (length (egr--items ctx))))
    (while (< cur target)
      (when (>= i n) (error "egr: document too short for pos %d" target))
      (let ((it (aref items i)))
        (setq cur (+ cur (egr--width (aref it 4)))
              endpos (+ endpos (egr--width (aref it 5)))
              i (1+ i))))
    (cons i endpos)))

(defun egr--advance1 (ctx op)
  (let* ((id (cons (aref op 0) (aref op 1)))
         (target (if (eq (aref op 3) 'del)
                     (gethash id (egr--deltargets ctx))
                   id))
         (rec (gethash target (egr--recs ctx))))
    (unless rec (error "egr: advance unknown %S" target))
    (if (eq (aref op 3) 'del)
        (progn
          (unless (>= (aref rec 4) 0) (error "egr: advance del state"))
          (aset rec 4 (1+ (aref rec 4))))
      (unless (= (aref rec 4) -1) (error "egr: advance ins state %S" (aref rec 4)))
      (aset rec 4 0))))

(defun egr--retreat1 (ctx op)
  (let* ((id (cons (aref op 0) (aref op 1)))
         (target (if (eq (aref op 3) 'del)
                     (gethash id (egr--deltargets ctx))
                   id))
         (rec (gethash target (egr--recs ctx))))
    (unless rec (error "egr: retreat unknown %S" target))
    (if (eq (aref op 3) 'del)
        (progn
          (unless (>= (aref rec 4) 1) (error "egr: retreat del state"))
          (aset rec 4 (1- (aref rec 4))))
      (unless (= (aref rec 4) 0) (error "egr: retreat ins state %S" (aref rec 4)))
      (aset rec 4 -1))))

(defun egr--integrate (ctx new-rec cursor)
  "Reference Fugue integrate.  CURSOR is a 2-vector (IDX ENDPOS)
mutated in place, as in the TypeScript."
  (let* ((items (egr--items ctx))
         (idx (aref cursor 0)))
    (when (and (< idx (length items))
               (= (aref (aref items idx) 4) -1))
      (let ((scanning nil)
            (scan-idx idx)
            (scan-endpos (aref cursor 1))
            (left-idx (1- idx))
            (n (length items))
            (done nil))
        (while (and (not done) (< scan-idx n))
          (let ((other (aref items scan-idx)))
            (if (/= (aref other 4) -1)
                (setq done t)
              (let* ((oleft (aref other 2))
                     (oleft-idx (if oleft (egr--find-idx ctx oleft) -1))
                     (right-idx (if (aref new-rec 3)
                                    (egr--find-idx ctx (aref new-rec 3))
                                  n))
                     (stop nil))
                (cond
                 ((< oleft-idx left-idx) (setq stop t))
                 ((= oleft-idx left-idx)
                  (let* ((oright (aref other 3))
                         (oright-idx (if oright
                                         (egr--find-idx ctx oright)
                                       n)))
                    (if (and (= oright-idx right-idx)
                             (< (egr--lv-cmp (aref new-rec 0)
                                             (aref other 0))
                                0))
                        (setq stop t)
                      (setq scanning (< oright-idx right-idx))))))
                (if stop
                    (setq done t)
                  (setq scan-endpos (+ scan-endpos
                                       (egr--width (aref other 5)))
                        scan-idx (1+ scan-idx))
                  (unless scanning
                    (aset cursor 0 scan-idx)
                    (aset cursor 1 scan-endpos)))))))))))

(defun egr--apply1 (ctx op)
  (let* ((id (cons (aref op 0) (aref op 1)))
         (pos (aref op 4))
         (cursor* (egr--find-by-cur-pos ctx pos))
         (cursor (vector (car cursor*) (cdr cursor*)))
         (items (egr--items ctx)))
    (if (eq (aref op 3) 'del)
        (let ((idx (aref cursor 0))
              (endpos (aref cursor 1)))
          (while (and (< idx (length items))
                      (/= (aref (aref items idx) 4) 0))
            (setq endpos (+ endpos (egr--width (aref (aref items idx) 5)))
                  idx (1+ idx)))
          (when (>= idx (length items)) (error "egr: delete falls off end"))
          (let ((rec (aref items idx)))
            (unless (= (aref rec 4) 0) (error "egr: delete target state"))
            (aset rec 4 1)
            (aset rec 5 1)
            (puthash id (aref rec 0) (egr--deltargets ctx))))
      ;; Hybrid placement: section 48 scan from the prepare
      ;; cursor over the full record list.  Precedes = base, or
      ;; the item's op is in this op's parent version.  Right
      ;; origins are generation right neighbors (slot 6).
      (let* ((idx (aref cursor 0))
             (oleft (if (= idx 0) nil (aref (aref items (1- idx)) 0)))
             (genr (aref op 6))
             (n (length items))
             (r-idx (if genr (egr--find-idx ctx genr) n))
             (scan idx)
             (done nil))
        (while (and (not done) (< scan n)
                    (not (and genr
                              (equal (aref (aref items scan) 0) genr))))
          (let* ((y (aref items scan))
                 (yid (aref y 0)))
            (if (or (equal (car yid) "base")
                    (< (cdr yid)
                       (egr--vv-count (aref op 2) (car yid))))
                (setq scan (1+ scan))
              (let* ((ygenr (aref y 6))
                     (yr (if ygenr (egr--find-idx ctx ygenr) n)))
                (if (> yr r-idx)
                    (setq scan (1+ scan))
                  (setq done t))))))
        (let ((rec (egr--record id (aref op 5) oleft nil 0 0 genr)))
          (puthash id rec (egr--recs ctx))
          (egr--splice-in ctx scan rec))))))

(defun egr--vv-count (vv agent)
  (or (cdr (assoc agent vv)) 0))

(defun egr--traverse (base-records storage-ops order-ops)
  "Replay ORDER-OPS (a topological order of STORAGE-OPS) over
BASE-RECORDS by retreat/advance.  Returns final text."
  (let* ((ctx (egr--ctx base-records))
         (cur-vv nil)
         (by-id (make-hash-table :test #'equal)))
    (dolist (op storage-ops)
      (puthash (cons (aref op 0) (aref op 1)) op by-id))
    (dolist (op order-ops)
      (let ((parents (aref op 2))
            (retreat nil) (advance nil))
        (dolist (o storage-ops)
          (let* ((sq (aref o 1))
                 (cur-c (egr--vv-count cur-vv (aref o 0)))
                 (par-c (egr--vv-count parents (aref o 0)))
                 (in-cur (< sq cur-c))
                 (in-par (< sq par-c)))
            (cond ((and in-cur (not in-par)) (push o retreat))
                  ((and (not in-cur) in-par) (push o advance)))))
        ;; RETREAT accumulated by push is in reverse storage order,
        ;; which is the reference retreat order.  ADVANCE likewise
        ;; (must be reversed back to storage order).
        (dolist (o retreat) (egr--retreat1 ctx o))
        (dolist (o (nreverse advance)) (egr--advance1 ctx o))
        (egr--apply1 ctx op)
        (setq cur-vv (copy-alist parents))
        (let ((cell (assoc (aref op 0) cur-vv)))
          (if cell (setcdr cell (1+ (aref op 1)))
            (push (cons (aref op 0) (1+ (aref op 1))) cur-vv)))))
    (apply #'concat
           (mapcar (lambda (r) (if (= (aref r 5) 0) (aref r 1) ""))
                   (append (egr--items ctx) nil)))))

;; --- probes ---

(defun egr--permutations (list)
  (if (null (cdr list))
      (list list)
    (let ((out nil))
      (dolist (x list)
        (dolist (rest (egr--permutations (delq x (copy-sequence list))))
          (push (cons x rest) out)))
      out)))

(defun egr--s5-probe ()
  (let* ((base (list (egr--record '("base" . 0) "A" nil nil 0 0 '("base" . 1))
                     (egr--record '("base" . 1) "B" '("base" . 0) nil 0 0 nil)))
         (x (vector "R1" 0 nil 'ins 1 "x" '("base" . 1)))
         (y (vector "R1" 1 '(("R1" . 1)) 'ins 1 "y" '("R1" . 0)))
         (p (vector "R2" 0 nil 'ins 1 "p" '("base" . 1)))
         (q (vector "R2" 1 '(("R2" . 1)) 'ins 1 "q" '("R2" . 0)))
         (storage (list x y p q))
         (results (make-hash-table :test #'equal))
         (n 0))
    (dolist (perm (egr--permutations storage))
      (when (and (< (cl-position x perm :test #'eq)
                    (cl-position y perm :test #'eq))
                 (< (cl-position p perm :test #'eq)
                    (cl-position q perm :test #'eq)))
        (setq n (1+ n))
        (puthash (egr--traverse base storage perm) t results)))
    (let ((texts nil))
      (maphash (lambda (k _v) (push k texts)) results)
      (princ (format "CRDT|probe|s5|extensions=%d|distinct=%d|%S\n"
                     n (hash-table-count results) (sort texts #'string<)))
      (egr--check "s5-hybrid-converge" 1 (hash-table-count results))
      (when (= 1 (hash-table-count results))
        (egr--check "s5-hybrid-canonical" "AqpyxB" (car texts))))))

(defun egr--readme-probe ()
  (let* ((a (vector "A" 0 nil 'ins 0 "A" nil))
         (b (vector "B" 0 nil 'ins 0 "B" nil))
         (storage (list a b))
         (fwd (egr--traverse nil storage storage))
         (rev (egr--traverse nil storage (list b a))))
    (princ (format "CRDT|probe|readme|forward=%S|reverse=%S\n" fwd rev))
    (egr--check "readme-converge" 1
                (if (equal fwd rev) 1 2))))

;; --- canonical (section 48) merge on origin form, for comparison ---

(defun egr--precedes-p (y x)
  (or (equal (aref y 5) "base")
      (and (equal (aref y 5) (aref x 5)) (< (aref y 6) (aref x 6)))
      (member (aref y 0) (aref x 7))))

(defun egr--index-of (doc id)
  (cl-position id doc :key (lambda (it) (aref it 0)) :test #'equal))

(defun egr--scan-insert (doc op)
  (let* ((l-idx (egr--index-of doc (aref op 2)))
         (r-idx (or (egr--index-of doc (aref op 3)) (length doc)))
         (i (1+ l-idx))
         (done nil))
    (unless l-idx (error "egr: left origin missing %s" (aref op 2)))
    (while (and (not done) (< i (length doc))
                (not (equal (aref (nth i doc) 0) (aref op 3))))
      (let ((y (nth i doc)))
        (cond
         ((egr--precedes-p y op)
          (setq i (1+ i)))
         (t
          (let ((yr (or (egr--index-of doc (aref y 3)) (length doc))))
            (cond
             ((> yr r-idx) (setq i (1+ i)))
             (t (setq done t))))))))
    (append (seq-take doc i) (cons op (seq-drop doc i)))))

(defun egr--merge-canonical (base-items ops)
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
        (setq doc (egr--scan-insert doc op))))
    (seq-remove (lambda (it) (gethash (aref it 0) deleted)) doc)))

(defun egr--text-of (items)
  (apply #'concat (mapcar (lambda (it) (aref it 1)) items)))

;; --- two-chain generator emitting both forms ---

(defun egr--rand (state n)
  (setcar state (mod (+ (* (car state) 1103515245) 12345) 2147483648))
  (mod (car state) n))

(defun egr--gen (replica seed base-ids)
  "Returns (PAPER-OPS ORIGIN-OPS), each in seq order.  Parents of
an op are the replica's own previous ops (count = paper seq);
the other replica is concurrent (count 0).  View mirrors the
section 51 generator: base plus own inserts minus own deletes."
  (let ((view (copy-sequence base-ids))
        (rng (list seed))
        (clock 0) (seqins 0) (pseq -1)
        (paper nil) (origin nil)
        (idmap (make-hash-table :test #'equal)))
    (let ((bn 0))
      (dolist (bid base-ids)
        (puthash bid (cons "base" bn) idmap)
        (setq bn (1+ bn))))
    (dotimes (_ egr--ops)
      (let ((r (egr--rand rng 100)))
        (setq pseq (1+ pseq))
        (let ((parents (if (= pseq 0) nil (list (cons replica pseq)))))
          (if (< r 80)
              (let* ((pos (egr--rand rng (1+ (length view))))
                     (l (if (> pos 0) (nth (1- pos) view) "START"))
                     (rr (if (< pos (length view)) (nth pos view) "END"))
                     (id (format "%s:%d" replica (setq seqins (1+ seqins))))
                     (text (format "%s-ins-%d\n" replica seqins))
                     (genr (unless (equal rr "END") (gethash rr idmap))))
                (setq clock (1+ clock))
                (push (vector replica pseq parents 'ins pos text genr) paper)
                (puthash id (cons replica pseq) idmap)
                (push (vector id text l rr clock replica seqins nil) origin)
                (setq view (append (seq-take view pos) (list id)
                                   (seq-drop view pos))))
            (when (> (length view) 0)
              (let* ((pos (egr--rand rng (length view)))
                     (victim (nth pos view)))
                (setq clock (1+ clock))
                (push (vector replica pseq parents 'del pos nil nil) paper)
                (push (vector ":del" victim nil nil clock replica seqins)
                      origin)
                (setq view (append (seq-take view pos)
                                   (seq-drop view (1+ pos))))))))))
    (list (nreverse paper) (nreverse origin))))

(defun egr--interleave (a b seed)
  (let ((rng (list seed)) (out nil))
    (while (or a b)
      (let ((take-a (cond ((null a) nil)
                          ((null b) t)
                          (t (= (egr--rand rng 2) 0)))))
        (if take-a
            (progn (push (car a) out) (setq a (cdr a)))
          (progn (push (car b) out) (setq b (cdr b))))))
    (nreverse out)))

(defun egr--timing ()
  (egr--s5-probe)
  (egr--readme-probe)
  (let* ((texts nil) (ids nil) (records nil) (prev-id nil)
         (origin-base nil))
    (dotimes (i egr--lines)
      (let ((id (format "b%d" i))
            (text (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                          i (1+ i) i)))
        (push text texts)
        (push id ids)
        (push (egr--record (cons "base" i) text prev-id nil 0 0
                           (if (< (1+ i) egr--lines)
                               (cons "base" (1+ i))
                             nil))
              records)
        (setq prev-id (cons "base" i))))
    (setq texts (nreverse texts) ids (nreverse ids)
          records (nreverse records))
    (let ((prev "START"))
      (dotimes (i egr--lines)
        (push (vector (nth i ids) (nth i texts) prev
                      (if (< (1+ i) egr--lines) (format "b%d" (1+ i)) "END")
                      0 "base" i nil)
              origin-base)
        (setq prev (nth i ids)))
      (setq origin-base (vconcat (nreverse origin-base))))
    (let* ((ra (egr--gen "A" 12345 ids))
           (rb (egr--gen "B" 987654321 ids))
           (storage (append (car ra) (car rb)))
           (origin-ops (append (cadr ra) (cadr rb)))
           (canonical (egr--text-of
                       (egr--merge-canonical origin-base origin-ops)))
           (orders (list (cons "storage" storage)
                         (cons "branch-rev" (append (car rb) (car ra)))
                         (cons "interleave111"
                               (egr--interleave (car ra) (car rb) 111))))
           (smoke (<= egr--ops 100))
           (results nil)
           (t-storage nil) (t-interleave nil))
      (when (not smoke)
        (setq orders (list (cons "storage" storage)
                           (cons "interleave111"
                                 (egr--interleave (car ra) (car rb) 111)))))
      (dolist (ord orders)
        (let ((t0 (float-time))
              (text nil))
          (setq text (egr--traverse records storage (cdr ord)))
          (let ((ms (* 1000.0 (- (float-time) t0))))
            (cond ((equal (car ord) "storage") (setq t-storage ms))
                  ((equal (car ord) "interleave111")
                   (setq t-interleave ms)))
            (push text results)
            (princ (format "CRDT|egref|order=%s|ms=%.2f|canonical-equal=%S\n"
                           (car ord) ms (equal text canonical))))))
      (egr--check "orders-converge" 1
                  (let ((h (make-hash-table :test #'equal)))
                    (dolist (x results) (puthash x t h))
                    (hash-table-count h)))
      (princ (format "CRDT|done|ops=%d|traverse-storage-ms=%s|traverse-interleave-ms=%s|bad=%d\n"
                     (length storage)
                     (if t-storage (format "%.2f" t-storage) "n/a")
                     (if t-interleave (format "%.2f" t-interleave) "n/a")
                     egr--bad)))))

(egr--timing)
