;;; egwalk_substchar.el --- subst-char match-read via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 317 (M1 wiring).
;; Fsubst_char_in_region's match test now reads via
;; rope_char_at_byte_and_len in multibyte buffers;
;; substituted bytes still written through the gap
;; pointer.  Bench: multibyte same-byte-length subs
;; (e-acute->e-grave, sharp-s->a-grave), no-match,
;; 2000-char region, unibyte buffer (byte path).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "xa" #xE9 #x20AC #xDF "ye" #xE9 "z")
  (subst-char-in-region (point-min) (point-max) #xE9 #xE8)
  (egr--check "substchar-mb"
              (string ?x ?a #xE8 #x20AC #xDF ?y ?e #xE8 ?z)
              (buffer-string))
  (subst-char-in-region (point-min) (point-max) #xDF #xE0)
  (egr--check "substchar-sharp" (string ?x ?a #xE8 #x20AC #xE0 ?y ?e #xE8 ?z)
              (buffer-string))
  (subst-char-in-region (point-min) (point-max) ?q ?Q)
  (egr--check "substchar-nomatch" (string ?x ?a #xE8 #x20AC #xE0 ?y ?e #xE8 ?z)
              (buffer-string)))

(with-temp-buffer
  (let ((i 0))
    (while (< i 2000)
      (insert (string (nth (% i 4) '(?a #xE9 ?b #x3BB))))
      (setq i (1+ i))))
  (subst-char-in-region (point-min) (point-max) #xE9 #xE8)
  (egr--check "substchar-large"
              (apply #'concat
                     (make-list 500 (string ?a #xE8 ?b #x3BB)))
              (buffer-string)))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "banana")
  (subst-char-in-region (point-min) (point-max) ?a ?A)
  (egr--check "substchar-unibyte" "bAnAnA" (buffer-string)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
