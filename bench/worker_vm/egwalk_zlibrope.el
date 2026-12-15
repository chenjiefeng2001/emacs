;;; egwalk_zlibrope.el --- zlib decompress reads via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 334 (M1 wiring).
;; Fzlib_decompress_region copies the compressed span
;; out of the rope mirror (buffer_rope_copy_bytes)
;; into stable malloc storage before inflate; freed
;; by unwind_decompress on every exit path.  Bench:
;; full 52k roundtrip, corrupt input unchanged,
;; truncated allow-partial prefix, empty region.
;; Skips (passes) when zlib is unavailable (main
;; sweep build has no zlib; verified on the zlib
;; build this section was developed against).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar zlr--b64 "eJztxzkNACAQALAdL4g6PiG4IcEFTlCCDJZ2a5R61p07tz5SiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiMjvPCnqQoM=")

(defun zlr--expected ()
  (let ((unit (string-as-unibyte
               (concat "abc" (string #xE9) (string #x20AC) "-def\n"))))
    (apply #'concat (make-list 4000 unit))))

(when (and (fboundp 'zlib-available-p) (zlib-available-p))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert (base64-decode-string zlr--b64))
    (egr--check "zlibrope-ret" t
                (zlib-decompress-region (point-min) (point-max)))
    (egr--check "zlibrope-full" (zlr--expected) (buffer-string)))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert "not zlib at all, honestly")
    (egr--check "zlibrope-corrupt-ret" nil
                (zlib-decompress-region (point-min) (point-max)))
    (egr--check "zlibrope-corrupt-unchanged" "not zlib at all, honestly"
                (buffer-string)))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert (substring (base64-decode-string zlr--b64) 0 50))
    (let ((ret (zlib-decompress-region (point-min) (point-max) t))
          (expected (zlr--expected)))
      (egr--check "zlibrope-partial-ret" t (or (eq ret t) (integerp ret)))
      (egr--check "zlibrope-partial-prefix"
                  (substring expected 0 (length (buffer-string)))
                  (buffer-string))))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (egr--check "zlibrope-empty-ret" nil
                (zlib-decompress-region (point-min) (point-max)))
    (egr--check "zlibrope-empty" "" (buffer-string))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
