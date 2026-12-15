;;; egwalk_ropeiter.el --- rope byte iterator vs gap -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 297 (M1c prototype).
;; crdt--rope-iter-substring materializes a byte span
;; char-by-char through the rope byte iterator (leaf
;; refill on crossing).  Bench: spans equal
;; buffer-substring across seed pairs, a buffer whose
;; 1024th char is multibyte (leaf-end char), a
;; 5000-char multi-leaf buffer, empty/full spans,
;; unibyte buffer, and out-of-range probes.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar rit--nspans 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun rit--bytes (charpos)
  (- (position-bytes charpos) (position-bytes (point-min))))

(defun rit--check-span (a b)
  (setq rit--nspans (1+ rit--nspans))
  (egr--check (format "ropeiter-%d-%d" a b)
              (buffer-substring a b)
              (crdt--rope-iter-substring (rit--bytes a) (rit--bytes b))))

(defun rit--check-pairs (positions)
  (dolist (a positions)
    (dolist (b positions)
      (when (<= a b)
        (rit--check-span a b)))))

(with-temp-buffer
  (insert (string ?a #xE9 #x20AC ?b #x9 ?x ?y ?z #x2014 #x3BB ?e))
  (rit--check-pairs
   (let (ps (p (point-min)))
     (while (<= p (point-max))
       (setq ps (append ps (list p)))
       (setq p (1+ p)))
     ps))
  ;; Leaf-end multibyte: 1023 a's, then EUR (the 1024th
  ;; char, last of leaf 1), then b's.
  (erase-buffer)
  (let ((i 0))
    (while (< i 1023)
      (insert ?a)
      (setq i (1+ i))))
  (insert #x20AC)
  (let ((i 0))
    (while (< i 50)
      (insert ?b)
      (setq i (1+ i))))
  (rit--check-pairs '(1 1023 1024 1025 1050 1074 1075))
  ;; Multi-leaf large buffer.
  (erase-buffer)
  (let ((i 0))
    (while (< i 5000)
      (insert (if (= (% i 7) 0)
                  (string #x20AC)
                (string (+ ?a (% i 26)))))
      (setq i (1+ i))))
  (rit--check-pairs '(1 1023 1024 1025 2048 4999 5001))
  (egr--check "ropeiter-full" (buffer-string)
              (crdt--rope-iter-substring 0 (rit--bytes (point-max))))
  (dolist (pair '((-1 1) (0 999999) (5 4)))
    (egr--check (format "ropeiter-oor-%s" pair) 'args-out-of-range
                (condition-case e
                    (progn (crdt--rope-iter-substring (car pair) (cadr pair))
                           'no-error)
                  (args-out-of-range 'args-out-of-range)))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "abcdef")
  (egr--check "ropeiter-unibyte" "cd"
              (crdt--rope-iter-substring 2 4))
  (egr--check "ropeiter-unibyte-mb" nil
              (multibyte-string-p (crdt--rope-iter-substring 0 6))))

(princ (format "CRDT|ropeiter|spans=%d|bad=%d\n" rit--nspans egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
