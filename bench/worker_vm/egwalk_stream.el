;;; egwalk_stream.el --- streaming + adversarial 4-peer  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 80.  Four peers (A-D) edit from
;; delivered views; gossip delivery is partial (60%/round),
;; partitioned ({A B}|{C D}) in rounds 5-9, healed after
;; round 20, with transport duplicates injected.  Stable-
;; frontier pruning (section 78) runs generically over the
;; four agents (watermark stalls across the partition).
;; Per-round per-peer rope closures are checked.  Streaming
;; section: batch sweep (200/1/16) on one arrival order,
;; reversed arrival, per-publish prefix checkpoints against
;; causal closures, and duplicate-order delivery (applied/
;; text checked; pending reported).  Shadow oplog exported
;; for the bun cross-check (agent-generic parent counts).

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar egr--ops (string-to-number (or (getenv "CRDT_OPS") "1000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;; --- records: [ID TEXT ORIGIN-LEFT RIGHT-PARENT CUR END] ---
;; ID is (AGENT . SEQ).  CUR: -1 not-yet-inserted, 0 inserted,
;; >=1 delete count.  END: 0 inserted, 1 deleted.

(defun egr--record (id text oleft rparent cur end)
  (vector id text oleft rparent cur end))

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
      (let* ((idx (aref cursor 0))
             (oleft (if (= idx 0) nil (aref (aref items (1- idx)) 0)))
             (rparent nil)
             (i idx))
        (while (and (< i (length items)) (not rparent))
          (let ((nx (aref items i)))
            (when (/= (aref nx 4) -1)
              (setq rparent (if (equal (aref nx 2) oleft)
                                (aref nx 0)
                              nil))
              (setq i (length items))))
          (setq i (1+ i)))
        (let ((rec (egr--record id (aref op 5) oleft rparent 0 0)))
          (puthash id rec (egr--recs ctx))
          (egr--integrate ctx rec cursor)
          (egr--splice-in ctx (aref cursor 0) rec))))))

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
  (let* ((base (list (egr--record '("base" . 0) "A" nil nil 0 0)
                     (egr--record '("base" . 1) "B" '("base" . 0) nil 0 0)))
         (x (vector "R1" 0 nil 'ins 1 "x"))
         (y (vector "R1" 1 '(("R1" . 1)) 'ins 1 "y"))
         (p (vector "R2" 0 nil 'ins 1 "p"))
         (q (vector "R2" 1 '(("R2" . 1)) 'ins 1 "q"))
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
      (egr--check "s5-reference" "AyxqpB" (car texts))
      (egr--check "s5-distinct" 1 (hash-table-count results))
      (egr--check "s5-c" "AyxqpB"
                  (crdt--egwalk-replay
                   (list (vector '("base" . 0) "A")
                         (vector '("base" . 1) "B"))
                   storage storage)))))

(defun egr--readme-probe ()
  (let* ((a (vector "A" 0 nil 'ins 0 "A"))
         (b (vector "B" 0 nil 'ins 0 "B"))
         (storage (list a b)))
    (egr--check "readme-ab" "AB" (egr--traverse nil storage storage))
    (egr--check "readme-ba" "AB" (egr--traverse nil storage (list b a)))))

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
        (paper nil) (origin nil))
    (dotimes (_ egr--ops)
      (let ((r (egr--rand rng 100)))
        (setq pseq (1+ pseq))
        (let ((parents (if (= pseq 0) nil (list (cons replica pseq)))))
          (if (< r 80)
              (let* ((pos (egr--rand rng (1+ (length view))))
                     (l (if (> pos 0) (nth (1- pos) view) "START"))
                     (rr (if (< pos (length view)) (nth pos view) "END"))
                     (id (format "%s:%d" replica (setq seqins (1+ seqins))))
                     (text (format "%s-ins-%d\n" replica seqins)))
                (setq clock (1+ clock))
                (push (vector replica pseq parents 'ins pos text) paper)
                (push (vector id text l rr clock replica seqins nil) origin)
                (setq view (append (seq-take view pos) (list id)
                                   (seq-drop view pos))))
            (when (> (length view) 0)
              (let* ((pos (egr--rand rng (length view)))
                     (victim (nth pos view)))
                (setq clock (1+ clock))
                (push (vector replica pseq parents 'del pos nil) paper)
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

;; --- shuffled delivery over paper ops (section 66) ---

(defvar egr--batch (string-to-number (or (getenv "CRDT_BATCH") "200")))

(defun egr--shuffle (list seed)
  (let* ((v (vconcat list)) (rng (list seed)) (n (length v)))
    (dotimes (k n)
      (let* ((i (- n 1 k)) (j (egr--rand rng (1+ i))) (tmp (aref v i)))
        (aset v i (aref v j)) (aset v j tmp)))
    (append v nil)))

(defvar egr--agents '("A" "B" "C" "D"))

(defun stream--deliver (base-snap base-pairs storage order batch label
                        expected-text expected-applied expected-pending)
  "One timed C `crdt--pdeliver' call; checks text/applied (and
pending when EXPECTED-PENDING is non-nil)."
  (let* ((t0 (float-time))
         (res (crdt--pdeliver base-snap base-pairs storage order batch))
         (elapsed (* 1000.0 (- (float-time) t0))))
    (egr--check (format "stream-%s-text" label) expected-text (aref res 4))
    (egr--check (format "stream-%s-applied" label) expected-applied
                (aref res 0))
    (when expected-pending
      (egr--check (format "stream-%s-pending" label) expected-pending
                  (aref res 3)))
    (princ (format (concat "CRDT|stream|label=%s|batch=%d|applied=%d|"
                           "buffered=%d|maxdepth=%d|pending=%d|"
                           "deliver=%.2f|effect-ops=%d|bad=%d\n")
                   label batch (aref res 0) (aref res 1) (aref res 2)
                   (aref res 3) elapsed (aref res 5) egr--bad))
    res))

(defun stream--sort-by-storage (storage subset)
  "SUBSET (same vector objects) in STORAGE order."
  (let ((set (make-hash-table :test #'eq)) (out nil))
    (dolist (o subset) (puthash o t set))
    (dolist (o storage) (when (gethash o set) (push o out)))
    (nreverse out)))

(defun stream--closure (ops)
  "Causally delivered subset of adj-scale OPS (arrivals in OPS)."
  (let ((vv (mapcar (lambda (a) (cons a 0)) egr--agents))
        (remaining (append ops nil)) (delivered nil) (changed t))
    (while changed
      (setq changed nil)
      (let ((next nil))
        (dolist (o remaining)
          (if (cl-every (lambda (pr)
                          (>= (egr--vv-count vv (car pr)) (cdr pr)))
                        (aref o 2))
              (progn (push o delivered)
                     (setcdr (assoc (aref o 0) vv) (1+ (aref o 1)))
                     (setq changed t))
            (push o next)))
        (setq remaining next)))
    delivered))

(defun egr--timing ()
  (egr--s5-probe)
  (egr--readme-probe)
  (let* ((texts nil) (ids nil) (records nil) (prev-id nil)
         (base-pairs nil))
    (dotimes (i egr--lines)
      (let ((id (format "b%d" i))
            (text (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                          i (1+ i) i)))
        (push text texts)
        (push id ids)
        (push (egr--record (cons "base" i) text prev-id nil 0 0) records)
        (push (vector (cons "base" i) text) base-pairs)
        (setq prev-id (cons "base" i))))
    (setq texts (nreverse texts) ids (nreverse ids)
          records (nreverse records) base-pairs (nreverse base-pairs))
    (let* ((buf (get-buffer-create "stream-base"))
           (base-snap nil))
      (with-current-buffer buf
        (erase-buffer)
        (dolist (tx texts) (insert tx)))
      (setq base-snap (buffer-snapshot buf))
      (kill-buffer buf)
      (let* ((rng (list 424242))
             (peer-vvs (mapcar (lambda (a)
                                 (cons a (mapcar (lambda (x) (cons x 0))
                                                  egr--agents)))
                               egr--agents))
             (pools (mapcar (lambda (a) (cons a nil)) egr--agents))
             (oplog nil)              ; live (pruned) ops, creation order
             (full-oplog nil)         ; shadow, creation order via push
             (fold (mapcar (lambda (x) (cons x 0)) egr--agents))
             (rounds 25)
             (per-round (max 1 (/ egr--ops (* 4 rounds))))
             (total-pruned 0)
             (dup-injected 0)
             (orig-base-pairs base-pairs)
             (orig-base-snap base-snap))
        (cl-labels
            ((vv-of (rep) (cdr (assoc rep peer-vvs)))
             (fold-of (ag) (cdr (assoc ag fold)))
             (known-ops (vv)
                (seq-filter
                 (lambda (o) (< (aref o 1) (egr--vv-count vv (aref o 0))))
                 oplog))
             (adj-ops (ops)
               (mapcar (lambda (o)
                         (vector (aref o 0)
                                 (- (aref o 1) (fold-of (aref o 0)))
                                 (mapcar (lambda (ag)
                                           (cons ag (max 0 (- (egr--vv-count
                                                               (aref o 2) ag)
                                                              (fold-of ag)))))
                                         egr--agents)
                                 (aref o 3) (aref o 4) (aref o 5)))
                       ops))
             (adj-pairs (pairs wv)
               (mapcar (lambda (pr)
                         (let* ((id (aref pr 0))
                                (cell (assoc (car id) wv)))
                           (vector (if cell
                                       (cons (car id)
                                             (- (cdr id) (cdr cell)))
                                     id)
                                   (aref pr 1))))
                       pairs))
             (folded-p (o wv)
               (< (aref o 1) (cdr (assoc (aref o 0) wv))))
             (view-text-of (vv)
               (let* ((adj (adj-ops (known-ops vv))))
                 (apply #'concat
                        (mapcar (lambda (it) (aref it 1))
                                (crdt--egwalk-replay-items
                                 base-pairs adj adj)))))
             (drain2 (ops vv)
               ;; Deliver causally-ready ops; drop known duplicates.
               (let ((changed t) (left nil))
                 (while changed
                   (setq changed nil left nil)
                   (dolist (o ops)
                     (cond
                      ((< (aref o 1) (egr--vv-count vv (aref o 0)))
                       (setq changed t))
                      ((cl-every (lambda (pr)
                                   (>= (egr--vv-count vv (car pr))
                                       (cdr pr)))
                                 (aref o 2))
                       (setcdr (assoc (aref o 0) vv) (1+ (aref o 1)))
                       (setq changed t))
                      (t (push o left))))
                   (setq ops left))
                 ops))
             (edge-ok-p (src dst round)
               ;; Partition rounds 5-9: {A B} vs {C D}, no cross traffic.
               (or (not (and (>= round 5) (<= round 9)))
                   (= (if (member src '("A" "B")) 0 1)
                      (if (member dst '("A" "B")) 0 1))))
             (make-op (rep vv)
               (let* ((known (known-ops vv))
                      (adj (adj-ops known))
                      (view (crdt--egwalk-replay-items
                             base-pairs adj adj))
                      (seq (egr--vv-count vv rep))
                      (parents (mapcar (lambda (pr)
                                         (cons (car pr) (cdr pr)))
                                       vv))
                      (r (egr--rand rng 100)))
                 (cond
                  ((< r 80)
                   (vector rep seq parents 'ins
                           (egr--rand rng (1+ (length view)))
                           (format "%s-ins-%d\n" rep (1+ seq))))
                  ((> (length view) 0)
                   (vector rep seq parents 'del
                           (egr--rand rng (length view)) nil))
                  (t nil)))))
          (dotimes (round rounds)
            (dolist (rep egr--agents)
              (dotimes (_ per-round)
                (let* ((mine (vv-of rep))
                       (op (make-op rep mine)))
                  (when op
                    (setq oplog (append oplog (list op)))
                    (push op full-oplog)
                    (setcdr (assoc rep mine) (1+ (aref op 1)))
                    (dolist (dst egr--agents)
                      (unless (equal dst rep)
                        (let ((cell (assoc dst pools)))
                          (setcdr cell (cons op (cdr cell))))))))))
            ;; Delivery attempts: 60% per op per round (full after
            ;; round 20), partition-respecting; held ops stay queued.
            (dolist (dst egr--agents)
              (let ((attempt nil) (hold nil)
                    (inbox (cdr (assoc dst pools))) (vv (vv-of dst)))
                (dolist (o inbox)
                  (if (or (>= round 20)
                          (and (edge-ok-p (aref o 0) dst round)
                               (< (egr--rand rng 100) 60)))
                      (push o attempt)
                    (push o hold)))
                (when (and (> round 2) (< (egr--rand rng 100) 30))
                  (let ((known (known-ops vv)))
                    (when known
                      (push (nth (egr--rand rng (length known)) known)
                            attempt)
                      (setq dup-injected (1+ dup-injected)))))
                (setcdr (assoc dst pools)
                        (append (drain2 attempt vv) hold))))
            ;; Watermark prune every 5 rounds (generic folds).
            (when (= (mod round 5) 4)
              (let ((wv (mapcar (lambda (ag)
                                  (cons ag (apply #'min
                                                  (mapcar (lambda (p)
                                                            (egr--vv-count
                                                             (cdr p) ag))
                                                          peer-vvs))))
                                egr--agents)))
                (let ((changed t))
                  (while changed
                    (setq changed nil)
                    (dolist (o oplog)
                      (unless (folded-p o wv)
                        (dolist (ag egr--agents)
                          (let ((pc (egr--vv-count (aref o 2) ag))
                                (cell (assoc ag wv)))
                            (when (< pc (cdr cell))
                              (setcdr cell pc)
                              (setq changed t))))))))
                (let ((prefix (seq-filter (lambda (o) (folded-p o wv))
                                          oplog)))
                  (unless prefix
                    (princ (format "CRDT|watermark-stall|round=%d|live=%d|pruned-total=%d|wv=%s\n"
                                   round (length oplog) total-pruned
                                   (mapconcat (lambda (c)
                                                (format "%s=%d" (car c)
                                                        (cdr c)))
                                              wv ","))))
                  (when prefix
                    (let* ((adj-prefix (adj-ops prefix))
                           (raw-pairs (crdt--egwalk-replay-items
                                       base-pairs adj-prefix adj-prefix))
                           (new-pairs (adj-pairs raw-pairs wv))
                           (new-text (apply #'concat
                                            (mapcar (lambda (it)
                                                      (aref it 1))
                                                    new-pairs)))
                           (nbuf (get-buffer-create "stream-fold"))
                           (new-snap nil)
                           (new-records nil)
                           (prev nil))
                      (with-current-buffer nbuf
                        (erase-buffer)
                        (insert new-text))
                      (setq new-snap (buffer-snapshot nbuf))
                      (kill-buffer nbuf)
                      (dolist (pr new-pairs)
                        (push (egr--record (aref pr 0) (aref pr 1) prev
                                           nil 0 0)
                              new-records)
                        (setq prev (aref pr 0)))
                      (setq records (nreverse new-records)
                            base-pairs new-pairs
                            base-snap new-snap
                            oplog (seq-remove
                                   (lambda (o) (folded-p o wv)) oplog)
                            total-pruned (+ total-pruned (length prefix)))
                      (dolist (cell pools)
                        (setcdr cell (seq-remove
                                      (lambda (o) (folded-p o wv))
                                      (cdr cell))))
                      (dolist (ag egr--agents)
                        (setcdr (assoc ag fold)
                                (cdr (assoc ag wv))))
                      (princ (format "CRDT|watermark|round=%d|live=%d|pruned-total=%d\n"
                                     round (length oplog)
                                     total-pruned)))))))
            ;; Per-peer closure via C delivery over known set.
            (dolist (rep egr--agents)
              (let* ((vv (vv-of rep)) (adj (adj-ops (known-ops vv)))
                     (res (crdt--pdeliver
                           base-snap base-pairs adj
                           (egr--shuffle adj (+ 7000 round))
                           egr--batch)))
                (egr--check (format "round%d-%s-closure" round rep)
                            (view-text-of vv) (aref res 4))
                (egr--check (format "round%d-%s-pending" round rep)
                            0 (aref res 3)))))
          (dolist (dst egr--agents)
            (setcdr (assoc dst pools)
                    (drain2 (cdr (assoc dst pools)) (vv-of dst))))
          (let* ((storage oplog)
                 (full-storage (nreverse (copy-sequence full-oplog)))
                 (adj-storage (adj-ops storage))
                 (oneshot-text (crdt--egwalk-replay base-pairs adj-storage
                                                    adj-storage)))
            (dolist (rep egr--agents)
              (egr--check (format "peer-final-%s" rep) oneshot-text
                          (view-text-of (vv-of rep))))
            (egr--check "pools-empty" t
                        (cl-every (lambda (c) (null (cdr c))) pools))
            (egr--check "live-conservation" t
                        (= (+ (length storage) total-pruned)
                           (length full-storage)))
            (egr--check "pruned-some" t (> total-pruned 0))
            (egr--check "dup-injected-some" t (> dup-injected 0))
            (when (<= egr--ops 600)
              (let ((trav (egr--traverse records adj-storage
                                         adj-storage)))
                (unless (equal oneshot-text trav)
                  (princ (format "CRDT|traverse-debug|records=%d|storage=%d|olen=%d|tlen=%d\n"
                                 (length records) (length adj-storage)
                                 (length oneshot-text) (length trav))))
                (egr--check "dual-oneshot-elisp" oneshot-text trav)))
            (let ((export-path (getenv "CRDT_EXPORT")))
              (when export-path
                (with-temp-file export-path
                  (dolist (op full-storage)
                    (insert (format "%s\t%d\t%s\t%d\t%s\t%s\n"
                                    (aref op 0) (aref op 1) (aref op 3)
                                    (aref op 4)
                                    (mapconcat
                                     (lambda (ag)
                                       (format "%s=%d" ag
                                               (egr--vv-count
                                                (aref op 2) ag)))
                                     egr--agents ",")
                                    (string-replace
                                     "\n" "\\n" (or (aref op 5) ""))))))))
            (let ((oneshot-path (getenv "CRDT_EXPORT_ONESHOT")))
              (when oneshot-path
                (with-temp-file oneshot-path
                  (insert oneshot-text))))
            ;; Streaming over the shadow full oplog against the
            ;; original base (the pruned live set may be empty by
            ;; now): batch sweep, reversed arrival, per-publish
            ;; prefix checkpoints, duplicate-order delivery.
            (let* ((full-adj full-storage)
                   (oneshot-full (crdt--egwalk-replay
                                  orig-base-pairs full-adj full-adj)))
              (unless (equal oneshot-text oneshot-full)
                (let* ((n (min (length oneshot-text) (length oneshot-full)))
                       (i 0))
                  (while (and (< i n)
                              (equal (aref oneshot-text i)
                                     (aref oneshot-full i)))
                    (setq i (1+ i)))
                  (princ (format "CRDT|oneshot-debug|olen=%d|flen=%d|diverge=%d|o=%S|f=%S\n"
                                 (length oneshot-text) (length oneshot-full) i
                                 (substring oneshot-text i
                                            (min (length oneshot-text)
                                                 (+ i 40)))
                                 (substring oneshot-full i
                                            (min (length oneshot-full)
                                                 (+ i 40)))))))
              (egr--check "stream-oneshot-full" oneshot-text oneshot-full)
              (let ((order (egr--shuffle full-adj 4242)))
                (dolist (bt '(200 1 16))
                  (stream--deliver orig-base-snap orig-base-pairs
                                   full-adj order
                                   bt (format "batch%d" bt) oneshot-full
                                   (length full-adj) 0))
                (stream--deliver orig-base-snap orig-base-pairs
                                 full-adj
                                 (reverse (copy-sequence full-adj))
                                 200 "reversed" oneshot-full
                                 (length full-adj) 0))
              (let* ((order (egr--shuffle full-adj 777))
                     (n (length order)))
                (dotimes (k 8)
                  (let* ((m (/ (* (1+ k) n) 8))
                         (prefix (seq-take order m))
                         (delivered (stream--closure prefix))
                         (del-sorted (stream--sort-by-storage
                                      full-adj delivered))
                         (expected (apply #'concat
                                          (mapcar (lambda (it) (aref it 1))
                                                  (crdt--egwalk-replay-items
                                                   orig-base-pairs del-sorted
                                                   del-sorted)))))
                    (stream--deliver orig-base-snap orig-base-pairs
                                     full-adj
                                     prefix 200 (format "prefix%d" (1+ k))
                                     expected (length delivered)
                                     (- m (length delivered))))))
              (let* ((order (egr--shuffle full-adj 999))
                     ;; First 50 arrivals duplicated back-to-back
                     ;; (while still buffered): applied/text must
                     ;; hold; pending is reported, not asserted.
                     (dup-order (let ((out nil))
                                  (dolist (o (seq-take order 50))
                                    (push o out) (push o out))
                                  (append (nreverse out)
                                          (seq-drop order 50)))))
                (stream--deliver orig-base-snap orig-base-pairs
                                 full-adj dup-order
                                 200 "duplicates" oneshot-full
                                 (length full-adj) nil)))
            (princ (format "CRDT|done|ops=%d|live=%d|dup-injected=%d|bad=%d\n"
                           (length full-storage) (length storage)
                           dup-injected egr--bad))))))))

(egr--timing)
