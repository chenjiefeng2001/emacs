;;; egwalk_ropesubbytes.el --- rope span copy-out vs gap -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 295 (M1b prototype).
;; crdt--rope-substring-bytes copies a byte span out of
;; the current buffer's rope mirror.  Bench: for char
;; boundary pairs, the copy equals buffer-substring
;; (gap read) -- seed, post-edit, multi-leaf large
;; buffer, empty spans, full span, unibyte buffer,
;; and out-of-range probes.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar rsb--nspans 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun rsb--bytes (charpos)
  (- (position-bytes charpos) (position-bytes (point-min))))

(defun rsb--check-span (a b)
  (setq rsb--nspans (1+ rsb--nspans))
  (egr--check (format "ropesubbytes-%d-%d" a b)
              (buffer-substring a b)
              (crdt--rope-substring-bytes (rsb--bytes a) (rsb--bytes b))))

(defun rsb--check-all-pairs (positions)
  (dolist (a positions)
    (dolist (b positions)
      (when (<= a b)
        (rsb--check-span a b)))))

(with-temp-buffer
  (insert (string ?a #xE9 #x20AC ?b #x9 ?x ?y ?z #x2014 #x3BB ?e))
  (rsb--check-all-pairs
   (let (ps (p (point-min)))
     (while (<= p (point-max))
       (setq ps (append ps (list p)))
       (setq p (1+ p)))
     ps))
  (goto-char (point-max))
  (insert "tail" #x3BB)
  (goto-char (point-min))
  (delete-char 2)
  (rsb--check-span (point-min) (+ (point-min) 3))
  (rsb--check-span (point-min) (point-max))
  ;; Multi-leaf: 5000 chars, spans crossing 1024-char leaves.
  (erase-buffer)
  (let ((i 0))
    (while (< i 5000)
      (insert (if (= (% i 7) 0)
                  (string #x20AC)
                (string (+ ?a (% i 26)))))
      (setq i (1+ i))))
  (dolist (a '(1 1023 1024 1025 2048 2500 4999 5001))
    (dolist (b '(1 1023 1024 1025 2048 2500 4999 5001))
      (when (<= a b)
        (rsb--check-span a b))))
  (egr--check "ropesubbytes-full" (buffer-string)
              (crdt--rope-substring-bytes 0 (rsb--bytes (point-max))))
  ;; Bounds.
  (dolist (pair '((-1 1) (0 999999) (5 4)))
    (egr--check (format "ropesubbytes-oor-%s" pair) 'args-out-of-range
                (condition-case e
                    (progn (crdt--rope-substring-bytes (car pair) (cadr pair))
                           'no-error)
                  (args-out-of-range 'args-out-of-range)))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "abcdef")
  (egr--check "ropesubbytes-unibyte" "cd"
              (crdt--rope-substring-bytes 2 4))
  (egr--check "ropesubbytes-unibyte-mb" nil
              (multibyte-string-p (crdt--rope-substring-bytes 0 6))))

(princ (format "CRDT|ropesubbytes|spans=%d|bad=%d\n" rsb--nspans egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
