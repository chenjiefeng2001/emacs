;;; egwalk_isopubedge.el --- publication edge semantics -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 307.  Edges of section 303's
;; live publication, marker-synchronized:
;;  - makunbound of a published var in the iso thread
;;    unbinds the shared cell live; after join main can
;;    defvar it fresh.
;;  - a let-binding of a published var in the iso
;;    thread does not propagate (only plain SET does).
;;  - two iso threads defvar-ing the same fresh var:
;;    the first publishes; the second's setqs stay
;;    isolated; main keeps the first value at, during,
;;    and after both joins.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar pubedge-logbuf nil)

(defun pubedge--mark (txt)
  (with-current-buffer pubedge-logbuf
    (erase-buffer)
    (insert txt)))

(defun pubedge--wait (txt)
  (let ((deadline (+ (float-time) 10)))
    (while (and (< (float-time) deadline)
                (not (with-current-buffer pubedge-logbuf
                       (string-match-p txt (buffer-string)))))
      (sleep-for 0.005))))

(setq pubedge-logbuf (get-buffer-create "pubedge-log"))

;; Case 1: makunbound publishes live.
(let ((th (make-thread
           (lambda ()
             (defvar pubedge-var 42)
             (pubedge--mark "def1")
             (while (not (with-current-buffer pubedge-logbuf
                           (string-match-p "unbind1" (buffer-string))))
               (sleep-for 0.005))
             (makunbound 'pubedge-var)
             (pubedge--mark "unbound1")
             (sleep-for 0.3))
           nil nil t)))
  (pubedge--wait "def1")
  (egr--check "isopubedge-live42" 42 pubedge-var)
  (pubedge--mark "unbind1")
  (pubedge--wait "unbound1")
  (egr--check "isopubedge-void-live" 'void-variable
              (condition-case e
                  (progn pubedge-var 'no-error)
                (void-variable 'void-variable)))
  (thread-join th)
  (egr--check "isopubedge-void-after" 'void-variable
              (condition-case e
                  (progn pubedge-var 'no-error)
                (void-variable 'void-variable)))
  (defvar pubedge-var 43)
  (egr--check "isopubedge-redef" 43 pubedge-var))

;; Case 2: let does not propagate.
(let ((th (make-thread
           (lambda ()
             (defvar pubedge2-var 42)
             (pubedge--mark "def2")
             (while (not (with-current-buffer pubedge-logbuf
                           (string-match-p "go2" (buffer-string))))
               (sleep-for 0.005))
             (let ((pubedge2-var 99))
               (pubedge--mark "inlet")
               (while (not (with-current-buffer pubedge-logbuf
                             (string-match-p "donelet" (buffer-string))))
                 (sleep-for 0.005)))
             (pubedge--mark "letdone")
             (sleep-for 0.2))
           nil nil t)))
  (pubedge--wait "def2")
  (pubedge--mark "go2")
  (pubedge--wait "inlet")
  (egr--check "isopubedge-let-isolated" 42 pubedge2-var)
  (pubedge--mark "donelet")
  (pubedge--wait "letdone")
  (egr--check "isopubedge-after-let" 42 pubedge2-var)
  (thread-join th))

;; Case 3: two iso threads, same fresh variable.
(let* ((tha (make-thread
             (lambda ()
               (defvar race303-var 111)
               (pubedge--mark "Adef")
               (while (not (with-current-buffer pubedge-logbuf
                             (string-match-p "goA" (buffer-string))))
                 (sleep-for 0.005))
               (sleep-for 0.2))
             nil nil t)))
  (pubedge--wait "Adef")
  (egr--check "isopubedge-race-first" 111 race303-var)
  (let ((thb (make-thread
              (lambda ()
                (defvar race303-var 222)
                (setq race303-var 222)
                (pubedge--mark "Bset")
                (sleep-for 0.5))
              nil nil t)))
    (pubedge--wait "Bset")
    (egr--check "isopubedge-race-during-b" 111 race303-var)
    (thread-join thb)
    (egr--check "isopubedge-race-after-b" 111 race303-var))
  (pubedge--mark "goA")
  (thread-join tha)
  (egr--check "isopubedge-race-after-a" 111 race303-var))

(kill-buffer pubedge-logbuf)
(princ (format "CRDT|done|bad=%d\n" egr--bad))
