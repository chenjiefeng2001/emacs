;;; egwalk_transposepin.el --- observable semantics of transpose-regions -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 453.  Pins the behaviour of transpose-regions
;; before the write-facade migration of its in-place byte shuffle:
;; marker permutation (leave_markers nil) and marker stability
;; (leave_markers t), text properties, hook counts and delta, undo
;; entries and primitive-undo restore, the replay record, an unequal
;; byte-length transposition, and mirror consistency.  Values were
;; probed from the pre-change binary.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s|%S|%S\n" name expected actual))))

;; 1. markers follow the text by default.
(with-temp-buffer
  (insert "aaBBcc")
  (let ((m1 (copy-marker 2)) (m2 (copy-marker 4)) (m3 (copy-marker 6)))
    (transpose-regions 1 3 5 7)
    (egr--check "tspin-text" "ccBBaa" (buffer-string))
    (egr--check "tspin-markers" '(6 4 2)
                (list (marker-position m1) (marker-position m2)
                      (marker-position m3)))))

;; 2. leave_markers t keeps character positions.
(with-temp-buffer
  (insert "aaBBcc")
  (let ((m1 (copy-marker 2)) (m2 (copy-marker 4)) (m3 (copy-marker 6)))
    (transpose-regions 1 3 5 7 t)
    (egr--check "tspin-leave-markers" '(2 4 6)
                (list (marker-position m1) (marker-position m2)
                      (marker-position m3)))))

;; 3. text properties move with their regions.
(with-temp-buffer
  (insert "aaBBcc")
  (put-text-property 1 3 'face 'r1)
  (put-text-property 3 5 'face 'mid)
  (put-text-property 5 7 'face 'r2)
  (transpose-regions 1 3 5 7)
  (egr--check "tspin-props" '(r2 r2 mid mid r1 r1)
              (mapcar (lambda (i) (get-text-property i 'face))
                      (number-sequence 1 6))))

;; 4. One before- and one after-change with the whole-span delta.
(with-temp-buffer
  (insert "aaBBcc")
  (let ((before 0) (after 0) (deltas nil))
    (add-hook 'before-change-functions
              (lambda (_b _e) (setq before (1+ before))) nil t)
    (add-hook 'after-change-functions
              (lambda (b e l) (setq after (1+ after))
                (push (list b e l) deltas))
              nil t)
    (transpose-regions 1 3 5 7)
    (egr--check "tspin-hooks" '(1 1 ((1 7 6)))
                (list before after (nreverse deltas)))))

;; 5. Undo entries and primitive-undo restore.
(with-temp-buffer
  (insert "aaBBcc")
  (setq buffer-undo-list nil)
  (transpose-regions 1 3 5 7)
  (egr--check "tspin-undo"
              '((5 . 7) ("cc" . -5) (1 . 3) ("aa" . 1))
              buffer-undo-list)
  (primitive-undo 1 buffer-undo-list)
  (egr--check "tspin-undo-restored" "aaBBcc" (buffer-string)))

;; 6. One replay record for the equal-length splice.
(setq crdt-replay-limit 64)
(crdt--replay-clear)
(with-temp-buffer
  (insert "aaBBcc")
  (buffer-snapshot)
  (transpose-regions 1 3 5 7)
  (egr--check "tspin-replay" 1 (length crdt-replay-log)))
(crdt--replay-clear)

;; 7. Unequal byte lengths across multibyte text.
(with-temp-buffer
  (insert "fo(o[bar]b)az")
  (transpose-regions 4 8 9 14)
  (egr--check "tspin-unequal" "fo(]b)azro[ba" (buffer-string)))

;; 8. Mirror consistency after a multibyte transposition.
(with-temp-buffer
  (insert "héllo wörld")
  (buffer-snapshot)
  (transpose-regions 1 7 8 12)
  (let ((snap (buffer-snapshot)))
    (egr--check "tspin-text8" "örldwhéllo " (buffer-string))
    (egr--check "tspin-mirror" t
                (equal (buffer-snapshot-text snap) (buffer-string)))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
