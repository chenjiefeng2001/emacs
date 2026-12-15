;;; egwalk_translaterope.el --- translate-region decode via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 311 (M1 wiring).  The
;; translate-region-internal loop now decodes each
;; character from the rope mirror
;; (rope_char_at_byte_and_len) while writes still go
;; through the gap pointer/engine.  Bench: same-length
;; (in-place) and different-length (replace_range)
;; translations on multibyte text, a 2000-char buffer,
;; and a unibyte buffer (direct byte path unchanged);
;; results equal per-char Elisp mapping expectations.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar trp--tbl (make-char-table 'translation-table))
(aset trp--tbl ?a ?A)
(aset trp--tbl ?x #x20AC)
(aset trp--tbl #xE9 #xE8)

(defun trp--expected (s)
  (apply #'concat (mapcar (lambda (c)
                            (string (or (aref trp--tbl c) c)))
                          (string-to-list s))))

(with-temp-buffer
  (insert "abx" #xE9 #x20AC #x3BB "yz")
  (let ((orig (buffer-string)))
    (egr--check "translaterope-count" 3
                (translate-region (point-min) (point-max) trp--tbl))
    (egr--check "translaterope-text" (trp--expected orig) (buffer-string))))

(with-temp-buffer
  (let ((i 0))
    (while (< i 2000)
      (insert (string (nth (% i 5) '(?a ?x #xE9 ?q #x3BB))))
      (setq i (1+ i))))
  (let ((orig (buffer-string))
        (expected-count 0))
    (dolist (c (string-to-list orig))
      (unless (null (aref trp--tbl c))
        (setq expected-count (1+ expected-count))))
    (egr--check "translaterope-large-count" expected-count
                (translate-region (point-min) (point-max) trp--tbl))
    (egr--check "translaterope-large-text" (trp--expected orig)
                (buffer-string))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "abx")
  (translate-region (point-min) (point-max) trp--tbl)
  ;; Unibyte path (decode branch unchanged): ?a->A in
  ;; place; ?x->EURO keeps only the last UTF-8 byte (172) --
  ;; pre-existing replace_range-into-unibyte truncation.
  (egr--check "translaterope-unibyte"
              (unibyte-string ?A ?b #xAC)
              (buffer-string)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
