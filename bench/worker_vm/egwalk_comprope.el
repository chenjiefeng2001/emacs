;;; egwalk_comprope.el --- composition iterator reads via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 376 (M1 wiring).
;; find_automatic_composition (composite.c) is the
;; section 292 class-E site: its position_record
;; cur.p gap pointer persisted across the walk.
;; Buffer reads now go through the rope mirror
;; (POS_CHAR/POS_BYTE_AT); string reads keep the
;; pointer path.  Bench: find-composition-internal
;; projections probed pre-change AND A/B'd old-vs-
;; new binary (13 lines identical): static
;; compositions, automatic combining compositions,
;; gap-inside, multibyte tail, narrowing, backward
;; limit, unibyte, string argument, large buffer.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--proj (res)
  (if (null res)
      nil
    (let ((g (nth 2 res)))
      (list (nth 0 res) (nth 1 res)
            (cond ((not (vectorp g)) g)
                  ((integerp (aref g 0)) g)
                  (t (list (length g)
                           (mapcar (lambda (x)
                                     (if (vectorp x)
                                         (append (seq-drop x 1) nil)
                                       x))
                                   (append g nil)))))))))

;; Pin each case against its literal expected projection.
(defun egr--pin (name setup pos expected &optional limit string)
  (with-temp-buffer
    (funcall setup)
    (set-window-buffer (selected-window) (current-buffer))
    (egr--check name expected
                (egr--proj (find-composition-internal pos limit string t)))))

(egr--pin "comprope-static"
          (lambda () (insert "abc def ghi") (compose-region 2 4)) 3
          '(2 4 [98 99]))
(egr--pin "comprope-static-start"
          (lambda () (insert "abc def ghi") (compose-region 2 4)) 2
          '(2 4 [98 99]))
(egr--pin "comprope-nocmp" (lambda () (insert "abc def ghi")) 8 nil)

(defconst egr--auto
  '(1 3 (10 ((101 769) nil (1 101 101 1 0 1 1 0 nil)
             (1 769 769 0 0 0 1 0 nil) nil nil nil nil nil nil))))

(egr--pin "comprope-auto"
          (lambda () (insert "e" (string #x301) "x")) 1 egr--auto)
(egr--pin "comprope-auto-gap"
          (lambda () (insert "e" (string #x301) "x") (goto-char 1)) 1 egr--auto)
(egr--pin "comprope-auto-after-gap"
          (lambda () (insert "e" (string #x301) "x") (goto-char 3)) 1 egr--auto)
(egr--pin "comprope-auto-mb-tail"
          (lambda () (insert "xx" #x20AC "e" (string #x301) "y")) 4
          '(4 6 (10 ((101 769) nil (1 101 101 1 0 1 1 0 nil)
                     (1 769 769 0 0 0 1 0 nil) nil nil nil nil nil nil))))
(egr--pin "comprope-auto-narrow"
          (lambda () (insert "zz" "e" (string #x301) "x" "zz")
            (narrow-to-region 3 7)) 3
          '(3 5 (10 ((101 769) nil (1 101 101 1 0 1 1 0 nil)
                     (1 769 769 0 0 0 1 0 nil) nil nil nil nil nil nil))))
(egr--pin "comprope-auto-backward"
          (lambda () (insert "e" (string #x301) "x")) 3 egr--auto 1)
(egr--pin "comprope-unibyte"
          (lambda () (set-buffer-multibyte nil) (insert "abc")) 2 nil)
(egr--pin "comprope-string-arg"
          (lambda () (insert "dummy")) 1
          '(0 2 (10 ((101 769) nil (1 101 101 1 0 1 1 0 nil)
                     (1 769 769 0 0 0 1 0 nil) nil nil nil nil nil nil)))
          nil (concat "e" (string #x301) "x"))

(with-temp-buffer
  (let ((i 0))
    (while (< i 300)
      (insert "line " (number-to-string i) "\n")
      (setq i (1+ i))))
  (insert "e" (string #x301) " tail")
  (set-window-buffer (selected-window) (current-buffer))
  (egr--check "comprope-large" nil
              (egr--proj (find-composition-internal 2000 nil nil t))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
