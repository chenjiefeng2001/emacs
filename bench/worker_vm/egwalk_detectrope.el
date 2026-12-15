;;; egwalk_detectrope.el --- detect-coding-region via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 338 (M1 wiring).
;; Fdetect_coding_region analyzes a copy-out of the
;; region span (buffer_rope_substring_bytes) instead
;; of BYTE_POS_ADDR over the gap.  Bench: coding
;; lists probed pre-change (ascii, multibyte,
;; subrange, empty, unibyte raw UTF-8, highest-only,
;; gap-inside region).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "hello world\n")
  (egr--check "detectrope-ascii" '(undecided-unix)
              (detect-coding-region (point-min) (point-max))))

(with-temp-buffer
  (insert "caf" #xE9 " " #x20AC "\n")
  (egr--check "detectrope-mb"
              '(utf-8-unix utf-8-auto-unix iso-2022-7bit-unix)
              (detect-coding-region (point-min) (point-max)))
  (egr--check "detectrope-mb-highest" 'utf-8-unix
              (detect-coding-region (point-min) (point-max) t))
  (egr--check "detectrope-sub" '(undecided)
              (detect-coding-region 1 4))
  (egr--check "detectrope-empty" '(undecided)
              (detect-coding-region 2 2))
  (goto-char 3)
  (egr--check "detectrope-gapinside"
              '(utf-8-unix utf-8-auto-unix iso-2022-7bit-unix)
              (detect-coding-region (point-min) (point-max))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (concat "caf" (string #xE9) "\n")))
  (egr--check "detectrope-unibyte"
              '(utf-8-unix iso-latin-1-unix emacs-mule-unix
                in-is13194-devanagari-unix chinese-iso-8bit-unix
                utf-8-auto-unix japanese-shift-jis-unix
                chinese-big5-unix iso-2022-8bit-ss2-unix)
              (detect-coding-region (point-min) (point-max))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
