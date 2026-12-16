;;; egwalk_posindentrope.el --- position_indentation via rope bytepos loop -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 344 (M1 wiring).
;; position_indentation (indent.c, backing
;; `current-indentation') now walks a bytepos loop
;; over the rope mirror instead of BYTE_POS_ADDR
;; gap pointers with ceiling stops; skip_invisible
;; boundaries are char-based and unchanged.
;; Bench: current-indentation values probed
;; pre-change (spaces/tabs, tab-width, empty and
;; whitespace-only lines, multibyte space-category
;; candidates returning 0, invisible leading text,
;; unibyte buffer, narrowed region).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--case (name setup expected)
  (with-temp-buffer
    (funcall setup)
    (egr--check name expected (current-indentation))))

(egr--case "posindentrope-spaces4" (lambda () (insert "    abc")) 4)
(egr--case "posindentrope-tabspace" (lambda () (insert "\t abc")) 9)
(egr--case "posindentrope-line2tabs"
           (lambda () (insert "ab\n\t\txy") (goto-char 6)) 16)
(egr--case "posindentrope-empty" (lambda () nil) 0)
(egr--case "posindentrope-onlyspaces" (lambda () (insert "   ")) 3)
(egr--case "posindentrope-thirdline" (lambda () (insert "\n\n  x")) 2)
(egr--case "posindentrope-emspace" (lambda () (insert #x2003 #x2003 "x")) 0)
(egr--case "posindentrope-ideo" (lambda () (insert #x3000 "x")) 0)
(egr--case "posindentrope-nbsp" (lambda () (insert #xA0 "x")) 0)
(egr--case "posindentrope-invlead"
           (lambda () (insert "    abc")
             (put-text-property 1 3 'invisible t)) 2)
(egr--case "posindentrope-invalllead"
           (lambda () (insert "    abc")
             (put-text-property 1 5 'invisible t)) 0)
(egr--case "posindentrope-tabnl"
           (lambda () (insert " \t \nnext") (goto-char 2)) 9)
(egr--case "posindentrope-wide100"
           (lambda () (insert (make-string 100 ?\s) "x")) 100)
(egr--case "posindentrope-noindent" (lambda () (insert "abc")) 0)
(egr--case "posindentrope-crfirst" (lambda () (insert "\r  x")) 0)
(egr--case "posindentrope-midpoint"
           (lambda () (insert "      abc") (goto-char 3)) 6)
(egr--case "posindentrope-invtab"
           (lambda () (insert "\t  abc")
             (put-text-property 1 2 'invisible t)) 2)
(egr--case "posindentrope-tabw4"
           (lambda () (setq tab-width 4) (insert "\t x")) 5)
(egr--case "posindentrope-onlytab" (lambda () (insert " \t\t")) 16)
(egr--case "posindentrope-line1point"
           (lambda () (insert "  ab\n     cd") (goto-char 3)) 2)

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "  \ta")
  (egr--check "posindentrope-unibyte" 8 (current-indentation)))

(with-temp-buffer
  (insert #x2003 " " #xE9 "x")
  (egr--check "posindentrope-emmix" 0 (current-indentation)))

(with-temp-buffer
  (insert "xx    abcyy")
  (narrow-to-region 3 11)
  (goto-char (point-max))
  (egr--check "posindentrope-narrow" 4 (current-indentation)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
