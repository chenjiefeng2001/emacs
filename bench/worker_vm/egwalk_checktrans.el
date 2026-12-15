;;; egwalk_checktrans.el --- check_translation decode via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 319 (M1 wiring).
;; check_translation (multi-char translation rules in
;; Ftranslate_region_internal) decodes buffer chars
;; into its cache via rope_char_at_byte_and_len.
;; Bench: alist rule axy->XYZ (length-preserving
;; sequence replacement) twice in one buffer plus a
;; simple e-acute mapping, a 2000-char region, and a
;; no-match alist.  Expectations probed pre-change.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar ckt--tbl (make-char-table 'translation-table))
(aset ckt--tbl ?a (list (cons [?a ?x ?y] [?X ?Y ?Z])))
(aset ckt--tbl #xE9 #xE8)

(with-temp-buffer
  (insert "axyz" #xE9 "qaxy")
  (translate-region (point-min) (point-max) ckt--tbl)
  (egr--check "checktrans-basic" (string ?X ?Y ?Z ?z #xE8 ?q ?X ?Y ?Z)
              (buffer-string)))

(with-temp-buffer
  (let ((i 0))
    (while (< i 500)
      (insert "axy" #xE9)
      (setq i (1+ i))))
  (translate-region (point-min) (point-max) ckt--tbl)
  (egr--check "checktrans-large"
              (apply #'concat
                     (make-list 500 (string ?X ?Y ?Z #xE8)))
              (buffer-string)))

(with-temp-buffer
  (insert "axwz")
  (let ((tbl (make-char-table 'translation-table)))
    (aset tbl ?a (list (cons [?a ?x ?y] [?X ?Y ?Z])))
    (translate-region (point-min) (point-max) tbl)
    (egr--check "checktrans-nomatch" "axwz" (buffer-string))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
