;;; egwalk_readrope.el --- reader buffer/marker sources via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 323 (M1 wiring).
;; lread's buffer and marker sources decode multibyte
;; characters via rope_char_at_byte_and_len over
;; buffer_rope_sync.  Bench: sequential reads from a
;; multibyte buffer and via a marker equal the
;; string-source parses (multibyte symbols/strings),
;; EOF signals end-of-file, unibyte buffer unchanged.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar rdr--text
  (concat "(1 2 three) (" (string #xE9) " " (string #x20AC)
          ") :kw \"a\\nb\" [1 2.5] (quote (1 2)) sym-bol"))

(defun rdr--expected-forms ()
  (let ((pos 0)
        out)
    (while (< pos (length rdr--text))
      (let ((r (read-from-string rdr--text pos)))
        (setq out (append out (list (car r))))
        (setq pos (cdr r))))
    out))

(with-temp-buffer
  (insert rdr--text)
  (goto-char (point-min))
  (let ((got nil)
        (expected (rdr--expected-forms)))
    (dolist (_ expected)
      (setq got (append got (list (read (current-buffer))))))
    (egr--check "readrope-buffer-seq" expected got)
    (egr--check "readrope-buffer-eof" 'end-of-file
                (condition-case e
                    (progn (read (current-buffer)) 'no-error)
                  (end-of-file 'end-of-file)))))

(with-temp-buffer
  (insert rdr--text)
  (let ((m (copy-marker (point-min)))
        (expected (rdr--expected-forms)))
    (egr--check "readrope-marker-1" (nth 0 expected) (read m))
    (egr--check "readrope-marker-2" (nth 1 expected) (read m))
    (egr--check "readrope-marker-3" (nth 2 expected) (read m))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "(a b)")
  (goto-char (point-min))
  (egr--check "readrope-unibyte" '(a b) (read (current-buffer))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
