;;; egwalk_dispreadrope.el --- display iterator reads via rope -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 378 (M1 wiring).
;; Three batch-reachable display reads now go through
;; the rope mirror when it is current: next_element_
;; from_buffer's char fetch (xdisp 9977), and bidi's
;; char/byte fetches (1270/1405; multibyte buffers
;; only so the decode matches STRING_CHAR exactly).
;; Gap loops retained as fallback.  Bench: window-
;; text-pixel-size / line-pixel-height / vertical-
;; motion / move-point-visually / pos-visible /
;; window-text-height values pinned; every value was
;; probed pre-change and A/B'd old-vs-new binary
;; (23 lines identical), on fresh (fallback) and
;; built (rope) mirrors, after edits, with combi-
;; nations, narrowing, multibyte, and invisibility.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--try (thunk)
  (condition-case e (funcall thunk)
    (error (list (car e) (error-message-string e)))))

(defun egr--setup (text pos &optional build)
  (erase-buffer)
  (insert text)
  (set-window-buffer (selected-window) (current-buffer))
  (when build (crdt--rope-char-at 0))
  (goto-char pos))

;; Fresh (no mirror: fallback path), values from A/B.
(with-temp-buffer
  (egr--setup "abc def ghi\nsecond line here\nthird\n" 5)
  (egr--check "dispreadrope-fresh-wtps" '(7 . 1)
              (window-text-pixel-size nil (point-min) 8))
  (egr--check "dispreadrope-fresh-whole" '(16 . 3)
              (window-text-pixel-size))
  (egr--check "dispreadrope-fresh-lph" 1 (line-pixel-height))
  (egr--check "dispreadrope-fresh-vmotion" 2 (vertical-motion 2))
  (egr--check "dispreadrope-fresh-vmotion-back" -2
              (progn (goto-char (point-max)) (vertical-motion -2)))
  (egr--check "dispreadrope-fresh-posvis" nil (pos-visible-in-window-p 5))
  (egr--check "dispreadrope-fresh-movev" 7
              (progn (goto-char 6) (move-point-visually 1)))
  (egr--check "dispreadrope-fresh-movev-back" 6 (move-point-visually -1))
  (egr--check "dispreadrope-fresh-wth" 23 (window-text-height)))

;; Built mirror (rope path), values from A/B.
(with-temp-buffer
  (egr--setup "abc def ghi\nsecond line here\nthird\n" 5 t)
  (egr--check "dispreadrope-built-wtps" '(7 . 1)
              (window-text-pixel-size nil (point-min) 8))
  (egr--check "dispreadrope-built-whole" '(16 . 3)
              (window-text-pixel-size))
  (egr--check "dispreadrope-built-lph" 1 (line-pixel-height))
  (egr--check "dispreadrope-built-vmotion" 2 (vertical-motion 2))
  (egr--check "dispreadrope-built-vmotion-back" -2
              (progn (goto-char (point-max)) (vertical-motion -2)))
  (egr--check "dispreadrope-built-posvis" nil (pos-visible-in-window-p 5))
  (egr--check "dispreadrope-built-movev" 7
              (progn (goto-char 6) (move-point-visually 1)))
  (egr--check "dispreadrope-built-movev-back" 6 (move-point-visually -1))
  (egr--check "dispreadrope-built-wth" 23 (window-text-height)))

(with-temp-buffer
  (egr--setup (concat "x" (string #x20AC) "y" (string #x4E2D) "z\nsecond\n") 3 t)
  (egr--check "dispreadrope-mb-wtps" '(6 . 1)
              (window-text-pixel-size nil (point-min) 6))
  (egr--check "dispreadrope-mb-vmotion" 1 (vertical-motion 1))
  (egr--check "dispreadrope-mb-movev" 3
              (progn (goto-char 2) (move-point-visually 1))))

(with-temp-buffer
  (egr--setup "aaabbbcccdddeee\nfff\nggg\n" 12 t)
  (egr--check "dispreadrope-gap-wtps" '(11 . 1)
              (window-text-pixel-size nil (point-min) 12))
  (egr--check "dispreadrope-gap-vmotion" 1 (vertical-motion 1))
  (egr--check "dispreadrope-gap-movev" 18 (move-point-visually 2)))

(with-temp-buffer
  (egr--setup (apply #'concat (make-list 200 "line of text here\n")) 3000 t)
  (egr--check "dispreadrope-large-wtps" '(17 . 167)
              (window-text-pixel-size nil 1 3000))
  (egr--check "dispreadrope-large-vmotion" 100
              (progn (goto-char 1) (vertical-motion 100)))
  (egr--check "dispreadrope-large-movev" 2999
              (progn (goto-char 3000) (move-point-visually -1))))

(with-temp-buffer
  (egr--setup "abc\ndef\nghi\n" 2 t)
  (goto-char 6)
  (insert "XY")
  (delete-region 3 5)
  (egr--check "dispreadrope-edited-wtps" '(7 . 2)
              (window-text-pixel-size nil (point-min) (point-max)))
  (egr--check "dispreadrope-edited-vmotion" 2
              (progn (goto-char (point-min)) (vertical-motion 2))))

(with-temp-buffer
  (egr--setup (concat "e" (string #x301) "x\nnext\n") 1 t)
  (egr--check "dispreadrope-comp-wtps" '(1 . 1)
              (window-text-pixel-size nil (point-min) 3))
  (egr--check "dispreadrope-comp-vmotion" 1 (vertical-motion 1)))

;; Informational latency (not a check): full-window text sizing
;; of a 200-line buffer with the mirror built.
(with-temp-buffer
  (egr--setup (apply #'concat (make-list 200 "line of text here\n")) 3000 t)
  (let ((t0 (float-time)))
    (window-text-pixel-size nil 1 3000)
    (princ (format "CRDT|dispreadrope|lat-wtps=%.4f\n" (- (float-time) t0)))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
