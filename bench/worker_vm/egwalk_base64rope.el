;;; egwalk_base64rope.el --- base64 region reads via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 330 (M1 wiring).
;; base64-encode-region/decode-region now take their
;; input span from buffer_rope_substring_bytes (rope
;; copy-out) instead of BYTE_POS_ADDR over the gap.
;; Bench: multibyte-buffer ASCII roundtrips vs the
;; string variants, unibyte buffer with raw UTF-8
;; bytes, a long region, empty region.  (Non-ASCII in
;; a multibyte buffer is rejected by base64_encode_1
;; upstream, before and after this wiring.)

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "hello world, plain ascii!")
  (let ((orig (buffer-string)))
    (base64-encode-region (point-min) (point-max))
    (egr--check "base64rope-enc" (base64-encode-string orig)
                (buffer-string))
    (base64-decode-region (point-min) (point-max))
    (egr--check "base64rope-dec" orig (buffer-string))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (concat "h" (string #xE9) "llo "
                                     (string #x20AC))))
  (let ((orig (buffer-string)))
    (base64-encode-region (point-min) (point-max))
    (egr--check "base64rope-uni-enc" (base64-encode-string orig)
                (buffer-string))
    (base64-decode-region (point-min) (point-max))
    (egr--check "base64rope-uni-dec" orig (buffer-string))))

(with-temp-buffer
  (let ((orig (make-string 1000 ?a)))
    (insert orig)
    (base64-encode-region (point-min) (point-max) nil)
    (egr--check "base64rope-long-enc" (base64-encode-string orig nil)
                (buffer-string))
    (base64-decode-region (point-min) (point-max))
    (egr--check "base64rope-long-dec" orig (buffer-string))))

(with-temp-buffer
  (base64-encode-region (point-min) (point-max))
  (egr--check "base64rope-empty" "" (buffer-string)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
