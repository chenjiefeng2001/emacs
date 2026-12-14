;;; egwalk_cpscount.el --- CPS state counts per fiber body -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 171.  Static count of CPS
;; state-machine symbols in the macroexpansion of three
;; fiber bodies: the section 140 conccompare body, the
;; section 147 fiberstep work body, and a k=16 atoms
;; body (section 157).  `atoms' = cps-state-atom-*
;; bindings; `others' = other cps-state-* bindings
;; (binding/loop/yield states).  Per-yield transition
;; counts are estimated in WORKER_VM.md from these
;; totals plus the section 157 slope.

(require 'cl-lib)
(require 'generator)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun cc--walk (x acc)
  ;; ACC = (ATOMS OTHERS TOTAL); return updated acc.
  (cond
   ((consp x)
    (setq acc (cc--walk (car x) acc))
    (setq acc (cc--walk (cdr x) acc))
    (list (nth 0 acc) (nth 1 acc) (1+ (nth 2 acc))))
   ((symbolp x)
    (let ((s (symbol-name x)))
      (cond
       ((string-prefix-p "cps-state-atom" s)
        (list (1+ (nth 0 acc)) (nth 1 acc) (nth 2 acc)))
       ((string-prefix-p "cps-state-" s)
        (list (nth 0 acc) (1+ (nth 1 acc)) (nth 2 acc)))
       (t acc))))
   (t acc)))

(defun cc--count (label form)
  (let* ((exp (macroexpand form))
         (acc (cc--walk exp (list 0 0 0))))
    (egr--check (format "cc-%s-positive" label) t (> (nth 2 acc) 0))
    (princ (format "CRDT|cpscount-%s|atoms=%d|others=%d|conses=%d|bad=%d\n"
                   label (nth 0 acc) (nth 1 acc) (nth 2 acc) egr--bad))))

(cc--count "conccompare"
           '(iter-lambda ()
              (let ((snap nil) (delta 0))
                (dolist (h hunks)
                  (setq snap (buffer-snapshot-replace
                              snap (+ (aref h 0) delta)
                              (+ (aref h 1) delta) (aref h 2)))
                  (setq delta (+ delta (length (aref h 2))
                                 (- (aref h 0) (aref h 1))))
                  (aset branches idx snap)
                  (iter-yield idx))
                'done)))
(cc--count "fiberstep"
           '(iter-lambda ()
              (let ((snap nil) (end 0))
                (dotimes (i 10000)
                  (setq snap (buffer-snapshot-replace snap end end "x"))
                  (setq end (1+ end))
                  (iter-yield i))
                'done)))
(cc--count "atoms16"
           '(iter-lambda ()
              (let ((x 0))
                (dotimes (_ 20000)
                  (setq x (1+ x)) (setq x (1+ x)) (setq x (1+ x))
                  (setq x (1+ x)) (setq x (1+ x)) (setq x (1+ x))
                  (setq x (1+ x)) (setq x (1+ x)) (setq x (1+ x))
                  (setq x (1+ x)) (setq x (1+ x)) (setq x (1+ x))
                  (setq x (1+ x)) (setq x (1+ x)) (setq x (1+ x))
                  (setq x (1+ x))
                  (iter-yield x))
                x)))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
