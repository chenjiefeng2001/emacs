;;; egwalk_bfibernestsched.el --- nested bfiber scheduler -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 232.  The C group scheduler
;; called from inside a running bytecode fiber (nested
;; schedule): resume_one segment save/restore composes
;; (inner res_* = outer segment).  Cases:
;;   N1 happy path: outer yields, then schedules two
;;      inners to completion inside its segment;
;;   N2 inner signals: error propagates through the
;;      nested scheduler to the outer body's
;;      condition-case; first inner's completed steps
;;      retained, outer continues and finishes;
;;   N3 group cancel from inside: inner 0 sets the
;;      cell at its 3rd step; scheduler stops with
;;      counts (3 2), outer resumes normally after.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar bns--cur 0)
(defvar bns--states nil)
(defvar bns--cell nil)
(defvar bns--inners nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(define-error 'bfiber-err "bfiber test error")

(defvar bns--inner-body
  (byte-compile
   '(lambda ()
      (dotimes (_ 5)
        (aset bns--states bns--cur
              (1+ (aref bns--states bns--cur)))
        (when (and bns--cell (= bns--cur 0)
                   (= (aref bns--states bns--cur) 3))
          (setcar bns--cell t))
        (crdt--bfiber-yield (aref bns--states bns--cur)))
      'inner-fin)))

(defun bns--fresh-inners (body2)
  (setq bns--states (make-vector 2 0)
        bns--cell nil
        bns--inners (vector (crdt--bfiber-new bns--inner-body)
                            (crdt--bfiber-new body2)))
  bns--inners)

(defun bns--free-inners ()
  (dotimes (i 2) (crdt--bfiber-free (aref bns--inners i))))

;; N1.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (crdt--bfiber-yield 'outer-before)
              (let ((res (crdt--bfiber-schedule bns--inners 2 nil
                                                'bns--cur)))
                (crdt--bfiber-yield (list 'sched-done (append res nil)))
                'outer-fin))))))
  (bns--fresh-inners bns--inner-body)
  (egr--check "bfibernestsched-n1-y1" '(yield outer-before)
              (crdt--bfiber-resume f))
  (egr--check "bfibernestsched-n1-y2"
              '(yield (sched-done (inner-fin inner-fin)))
              (crdt--bfiber-resume f))
  (egr--check "bfibernestsched-n1-counts" '(5 5)
              (append bns--states nil))
  (egr--check "bfibernestsched-n1-d" '(done outer-fin)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f)
  (bns--free-inners))

;; N2.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((caught nil))
                (condition-case nil
                    (crdt--bfiber-schedule bns--inners 2 nil 'bns--cur)
                  (bfiber-err (setq caught t)))
                (crdt--bfiber-yield (list 'caught caught
                                          (aref bns--states 0)))
                'outer2-fin))))))
  (bns--fresh-inners
   (byte-compile
    '(lambda ()
       (dotimes (_ 2)
         (aset bns--states bns--cur
               (1+ (aref bns--states bns--cur)))
         (crdt--bfiber-yield (aref bns--states bns--cur)))
       (signal 'bfiber-err nil))))
  (egr--check "bfibernestsched-n2-y1" '(yield (caught t 4))
              (crdt--bfiber-resume f))
  (egr--check "bfibernestsched-n2-d" '(done outer2-fin)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f)
  (bns--free-inners))

;; N3.
(let ((f (crdt--bfiber-new
          (byte-compile
           '(lambda ()
              (let ((cell (cons nil nil)))
                (setq bns--cell cell)
                (let ((res (crdt--bfiber-schedule bns--inners 2 cell
                                                  'bns--cur)))
                  (crdt--bfiber-yield (append res nil))
                  'outer3-fin)))))))
  (bns--fresh-inners bns--inner-body)
  (egr--check "bfibernestsched-n3-y1" '(yield (cancelled cancelled))
              (crdt--bfiber-resume f))
  (egr--check "bfibernestsched-n3-counts" '(3 2)
              (append bns--states nil))
  (egr--check "bfibernestsched-n3-d" '(done outer3-fin)
              (crdt--bfiber-resume f))
  (crdt--bfiber-free f)
  (bns--free-inners))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
