;;; egwalk_ropeiterprev.el --- backward rope iterator vs gap -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 301 (M1d-E prototype).
;; crdt--rope-iter-prev-substring materializes a byte
;; span walking backward (leaf-local head scan, refill
;; at leaf boundaries).  Bench: spans equal
;; buffer-substring -- seed pairs, leaf-end multibyte
;; buffer walked backward across the boundary,
;; 5000-char multi-leaf buffer, full/empty, unibyte,
;; out-of-range probes.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar rtp--nspans 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun rtp--bytes (charpos)
  (- (position-bytes charpos) (position-bytes (point-min))))

(defun rtp--check-span (a b)
  (setq rtp--nspans (1+ rtp--nspans))
  (egr--check (format "ropeiterprev-%d-%d" a b)
              (buffer-substring a b)
              (crdt--rope-iter-prev-substring (rtp--bytes a) (rtp--bytes b))))

(defun rtp--check-pairs (positions)
  (dolist (a positions)
    (dolist (b positions)
      (when (<= a b)
        (rtp--check-span a b)))))

(with-temp-buffer
  (insert (string ?a #xE9 #x20AC ?b #x9 ?x ?y ?z #x2014 #x3BB ?e))
  (rtp--check-pairs
   (let (ps (p (point-min)))
     (while (<= p (point-max))
       (setq ps (append ps (list p)))
       (setq p (1+ p)))
     ps))
  ;; 1023 a's + EUR (1024th char) + b's: prev from inside
  ;; leaf 2 must land on the EUR whole in leaf 1.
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
  (rtp--check-pairs '(1 1023 1024 1025 1050 1074 1075))
  (erase-buffer)
  (let ((i 0))
    (while (< i 5000)
      (insert (if (= (% i 7) 0)
                  (string #x20AC)
                (string (+ ?a (% i 26)))))
      (setq i (1+ i))))
  (rtp--check-pairs '(1 1023 1024 1025 2048 4999 5001))
  (egr--check "ropeiterprev-full" (buffer-string)
              (crdt--rope-iter-prev-substring 0 (rtp--bytes (point-max))))
  (dolist (pair '((-1 1) (0 999999) (5 4)))
    (egr--check (format "ropeiterprev-oor-%s" pair) 'args-out-of-range
                (condition-case e
                    (progn (crdt--rope-iter-prev-substring (car pair) (cadr pair))
                           'no-error)
                  (args-out-of-range 'args-out-of-range)))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "abcdef")
  (egr--check "ropeiterprev-unibyte" "cd"
              (crdt--rope-iter-prev-substring 2 4))
  (egr--check "ropeiterprev-unibyte-mb" nil
              (multibyte-string-p (crdt--rope-iter-prev-substring 0 6))))

(princ (format "CRDT|ropeiterprev|spans=%d|bad=%d\n" rtp--nspans egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
