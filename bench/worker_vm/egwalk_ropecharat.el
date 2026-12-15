;;; egwalk_ropecharat.el --- rope char-at-bytepos vs gap -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 293 (M1a prototype).  crdt--rope-char-at
;; reads the current buffer's rope mirror by 0-based byte offset
;; (leaf-local decode).  Bench: every char position's gap read
;; (char-after/position-bytes) must equal the rope read, checked
;; after each of several edit rounds (the mirror is maintained
;; incrementally, section 210), plus an out-of-range probe.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar rca--nchecked 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun rca--check-all (tag)
  (let ((base (position-bytes (point-min))))
    (let ((p (point-min)))
      (while (< p (point-max))
        (setq rca--nchecked (1+ rca--nchecked))
        (egr--check (format "ropecharat-%s-%d" tag p)
                    (char-after p)
                    (crdt--rope-char-at (- (position-bytes p) base)))
        (setq p (1+ p))))))

(with-temp-buffer
  ;; Mixed ASCII/multibyte seed text.
  (insert (string ?a #xE9 #x20AC ?b #x9 ?x ?y ?z #x2014 #x3BB ?e))
  (rca--check-all "seed")
  ;; Edits: prepend, append, mid insert, delete range.
  (goto-char (point-min))
  (insert "PRE" #x3BB)
  (goto-char (point-max))
  (insert #x20AC "post")
  (goto-char (point-min))
  (search-forward "xyz")
  (insert #xE9 #xE9)
  (delete-region (- (point) 3) (point))
  (rca--check-all "edits")
  ;; Large buffer: many leaves (1024-char leaves), multibyte
  ;; sprinkled so chars sit near leaf boundaries too.
  (erase-buffer)
  (let ((i 0))
    (while (< i 5000)
      (insert (if (= (% i 7) 0)
                  (string #x20AC)
                (string (+ ?a (% i 26)))))
      (setq i (1+ i))))
  (rca--check-all "large")
  (delete-region (point-min) (+ (point-min) 2503))
  (rca--check-all "after-delete")
  ;; Bounds: -1 and total-bytes are out of range.
  (egr--check "ropecharat-neg" 'args-out-of-range
              (condition-case e
                  (progn (crdt--rope-char-at -1) 'no-error)
                (args-out-of-range 'args-out-of-range)))
  (egr--check "ropecharat-end" 'args-out-of-range
              (condition-case e
                  (progn (crdt--rope-char-at
                          (- (position-bytes (point-max))
                             (position-bytes (point-min))))
                         'no-error)
                (args-out-of-range 'args-out-of-range))))

(with-temp-buffer
  (egr--check "ropecharat-empty" 'args-out-of-range
              (condition-case e
                  (progn (crdt--rope-char-at 0) 'no-error)
                (args-out-of-range 'args-out-of-range))))

(princ (format "CRDT|ropecharat|checked=%d|bad=%d\n" rca--nchecked egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
