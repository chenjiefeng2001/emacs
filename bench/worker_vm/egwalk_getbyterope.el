;;; egwalk_getbyterope.el --- get-byte reads via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 351 (M1 wiring).
;; Fget_byte's buffer branch reads through the rope
;; mirror (rope_byte_at / rope_char_at_byte) instead
;; of PT_ADDR/CHAR_POS_ADDR; at buffer end it keeps
;; the old zero-byte result.  Bench: values and
;; error messages probed pre-change (multibyte and
;; unibyte buffers, byte8 chars, narrowed region,
;; empty buffer, string argument controls).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--try (thunk)
  (condition-case e (funcall thunk)
    (error (list (car e) (error-message-string e)))))

(with-temp-buffer
  (insert "ab" #xE9 #x20AC "x")
  (egr--check "getbyterope-mb1" 97 (get-byte 1))
  (egr--check "getbyterope-mb3"
              '(error "Not an ASCII nor an 8-bit character: 233")
              (egr--try (lambda () (get-byte 3))))
  (egr--check "getbyterope-mb4"
              '(error "Not an ASCII nor an 8-bit character: 8364")
              (egr--try (lambda () (get-byte 4))))
  (egr--check "getbyterope-mb5" 120 (get-byte 5))
  (egr--check "getbyterope-mb6"
              '(args-out-of-range "Args out of range: 6, 1, 6")
              (egr--try (lambda () (get-byte 6))))
  (egr--check "getbyterope-mb0"
              '(args-out-of-range "Args out of range: 0, 1, 6")
              (egr--try (lambda () (get-byte 0))))
  (goto-char 2)
  (egr--check "getbyterope-mbpt2" 98 (get-byte))
  (goto-char (point-max))
  (egr--check "getbyterope-mbend" 0 (get-byte))
  (goto-char (point-min))
  (egr--check "getbyterope-mbbeg" 97 (get-byte)))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (concat "a" (string #xE9) "x")))
  (egr--check "getbyterope-ub1" 97 (get-byte 1))
  (egr--check "getbyterope-ub2" 195 (get-byte 2))
  (egr--check "getbyterope-ub3" 169 (get-byte 3))
  (egr--check "getbyterope-ub4" 120 (get-byte 4))
  (egr--check "getbyterope-ub5"
              '(args-out-of-range "Args out of range: 5, 1, 5")
              (egr--try (lambda () (get-byte 5))))
  (goto-char (point-max))
  (egr--check "getbyterope-ubend" 0 (get-byte)))

(with-temp-buffer
  (insert (string-as-unibyte (string #xE9)))
  (egr--check "getbyterope-byte8" 195 (get-byte 1))
  (goto-char 1)
  (egr--check "getbyterope-byte8pt" 195 (get-byte)))

(with-temp-buffer
  (insert "abx")
  (narrow-to-region 1 3)
  (goto-char (point-max))
  (egr--check "getbyterope-narrowend" 120 (get-byte))
  (goto-char (point-min))
  (egr--check "getbyterope-narrowbeg" 97 (get-byte)))

(with-temp-buffer
  (insert "abx")
  (narrow-to-region 2 4)
  (egr--check "getbyterope-narrowpos1"
              '(args-out-of-range "Args out of range: 1, 2, 4")
              (egr--try (lambda () (get-byte 1))))
  (egr--check "getbyterope-narrowpos2" 98 (get-byte 2)))

(with-temp-buffer
  (egr--check "getbyterope-emptymb" 0 (get-byte))
  (egr--check "getbyterope-emptymbpos"
              '(args-out-of-range "Args out of range: 1, 1, 1")
              (egr--try (lambda () (get-byte 1)))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (egr--check "getbyterope-emptyub" 0 (get-byte)))

(egr--check "getbyterope-str0" 97
            (get-byte nil (concat "a" (string #xE9 #x20AC))))
(egr--check "getbyterope-str1"
            '(error "Not an ASCII nor an 8-bit character: 233")
            (egr--try (lambda () (get-byte 1 (concat "a" (string #xE9 #x20AC))))))
(egr--check "getbyterope-str2"
            '(error "Not an ASCII nor an 8-bit character: 8364")
            (egr--try (lambda () (get-byte 2 (concat "a" (string #xE9 #x20AC))))))
(egr--check "getbyterope-stroob"
            '(args-out-of-range "Args out of range: \"abc\", 5")
            (egr--try (lambda () (get-byte 5 "abc"))))
(egr--check "getbyterope-struni" 195
            (get-byte 1 (string-as-unibyte (concat "a" (string #xE9)))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
