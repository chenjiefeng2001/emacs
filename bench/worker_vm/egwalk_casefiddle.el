;;; egwalk_casefiddle.el --- casify decode via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 315 (M1 wiring).
;; do_casify_multibyte_region decodes each character
;; from the rope mirror (rope_char_at_byte_and_len);
;; writes unchanged (same-length memcpy through the
;; gap pointer, length-changing replace_range_2).
;; Bench: upcase/downcase/capitalize baselines incl.
;; length-changing mappings (sharp-s, fi ligature),
;; plus a 2000-char region.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "ab" #xDF #xE9 "fish " #xFB01 "le")
  (upcase-region (point-min) (point-max))
  (egr--check "casefiddle-up"
              (string ?A ?B ?S ?S #xC9 ?F ?I ?S ?H ?\s ?F ?I ?L ?E)
              (buffer-string)))

(with-temp-buffer
  (insert "AB" #xC9 #x3A3 #xFB01)
  (downcase-region (point-min) (point-max))
  (egr--check "casefiddle-down" (string ?a ?b #xE9 #x3C3 #xFB01)
              (buffer-string)))

(with-temp-buffer
  (insert "hello " #xDF "eta")
  (capitalize-region (point-min) (point-max))
  (egr--check "casefiddle-cap" "Hello Sseta" (buffer-string)))

(with-temp-buffer
  (let ((i 0)
        (unit (string ?a #xDF #xE9 #xFB01 ?x)))
    (while (< i 400)
      (insert unit)
      (setq i (1+ i)))
    (upcase-region (point-min) (point-max))
    (egr--check "casefiddle-large"
                (apply #'concat
                       (make-list 400 (string ?A ?S ?S #xC9 ?F ?I ?X)))
                (buffer-string))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
