;;; syntax-tests.el --- tests for syntax.el  -*- lexical-binding: t; -*-

;; Copyright (C) 2020-2026 Free Software Foundation, Inc.

;; This file is part of GNU Emacs.

;; GNU Emacs is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; GNU Emacs is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.

;;; Code:

(require 'ert)
(require 'syntax)

(ert-deftest syntax-propertize--shift-groups-and-backrefs ()
  "Test shifting of numbered groups and back-references in regexps."
  ;; A numbered group must be shifted.
  (should
   (string=
    (syntax-propertize--shift-groups-and-backrefs
     "\\(?2:[abc]+\\)foobar" 2)
    "\\(?4:[abc]+\\)foobar"))
  ;; A back-reference \1 on a normal sub-regexp context must be
  ;; shifted.
  (should
   (string=
    (syntax-propertize--shift-groups-and-backrefs "\\(a\\)\\1" 2)
    "\\(a\\)\\3"))
  ;; Shifting must not happen if the \1 appears in a character class,
  ;; or in a \{\} repetition construct (although \1 isn't valid there
  ;; anyway).
  (let ((rx-with-class "\\(a\\)[\\1-2]")
        (rx-with-rep "\\(a\\)\\{1,\\1\\}"))
    (should
     (string=
      (syntax-propertize--shift-groups-and-backrefs rx-with-class 2)
      rx-with-class))
    (should
     (string=
      (syntax-propertize--shift-groups-and-backrefs rx-with-rep 2)
      rx-with-rep)))
  ;; Now numbered groups and back-references in combination.
  (should
   (string=
    (syntax-propertize--shift-groups-and-backrefs
     "\\(?2:[abc]+\\)foo\\(\\2\\)" 2)
    "\\(?4:[abc]+\\)foo\\(\\4\\)"))
  ;; Emacs supports only the back-references \1,...,\9, so when a
  ;; shift would result in \10 or more, an error must be signaled.
  (should-error
   (syntax-propertize--shift-groups-and-backrefs "\\(a\\)\\3" 7)))

;;; Syntax properties carried across a buffer snapshot.

(defconst syntax-tests--snapshot-text
  (concat "(setq a '#s(hash-table data (k 1)))\n"
          "(setq b #&3\"\\377\")\n"
          "(setq c #^^[1 2 3])\n"
          "(setq d (list ?\\N{LATIN SMALL LETTER A}))\n"
          "(setq e '(|x| ,@(list 1)))\n"
          "(defun f () \"multi\nline\" (+ 1 2))\n"))

(defun syntax-tests--ppss-signature (pos)
  "Semantic fields of `syntax-ppss' at POS, to compare across buffers."
  (let ((s (syntax-ppss pos)))
    (list (nth 0 s) (nth 3 s) (nth 4 s) (nth 8 s))))

(defun syntax-tests--prop-signature (buffer)
  "Sorted list of the syntax properties captured from BUFFER.
Works for both interval-based buffers and parser-side tables, so it
can compare the two representations."
  (with-current-buffer buffer
    (let ((v (buffer-snapshot--syntax-properties))
          (out nil))
      (dotimes (i (length v))
        (let ((e (aref v i)))
          (push (list (aref e 0) (aref e 1) (aref e 2) (aref e 3)) out)))
      (sort out
            (lambda (a b)
              (cond ((/= (nth 0 a) (nth 0 b)) (< (nth 0 a) (nth 0 b)))
                    ((/= (nth 1 a) (nth 1 b)) (< (nth 1 a) (nth 1 b)))
                    (t (string< (symbol-name (nth 2 a))
                                (symbol-name (nth 2 b))))))))))

(ert-deftest buffer-snapshot-syntax-properties-needs-full-propertization ()
  "A snapshot that has not been propertized cannot carry properties."
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert syntax-tests--snapshot-text)
    (let ((snapshot (buffer-snapshot)))
      (should-not (buffer-snapshot-syntax-properties snapshot))
      (syntax-propertize (point-max))
      (should (buffer-snapshot-syntax-properties snapshot)))))

(ert-deftest buffer-snapshot-syntax-properties-invalid-after-change ()
  "A text change between snapshot and capture prevents carrying."
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert syntax-tests--snapshot-text)
    (syntax-propertize (point-max))
    (let ((snapshot (buffer-snapshot)))
      (should (buffer-snapshot-syntax-properties snapshot))
      (goto-char (point-min))
      (insert ";; a comment\n")
      (should-not (buffer-snapshot-syntax-properties snapshot)))))

(ert-deftest buffer-snapshot-syntax-properties-round-trip ()
  "Applying carried properties reproduces properties and parser state."
  (let ((reference (generate-new-buffer " *syntax-ref*"))
        (text nil)
        (carrier nil))
    (unwind-protect
        (progn
          (with-current-buffer reference
            (emacs-lisp-mode)
            (insert syntax-tests--snapshot-text)
            (syntax-propertize (point-max))
            (setq text (buffer-substring-no-properties (point-min) (point-max)))
            (let ((snapshot (buffer-snapshot)))
              (setq carrier (buffer-snapshot-syntax-properties snapshot))))
          (should carrier)
          (should (> (length (plist-get carrier :properties)) 0))
          (with-temp-buffer
            (emacs-lisp-mode)
            (insert text)
            (buffer-snapshot-apply-syntax-properties carrier)
            ;; Exercise the cooperative-yield path too.
            (buffer-snapshot-apply-syntax-properties carrier 3)
            (should (eq syntax-propertize-function nil))
            (should parse-sexp-lookup-properties)
            ;; The parser-side table must describe exactly the same runs
            ;; as the interval tree it was captured from.
            (should (equal (syntax-tests--prop-signature (current-buffer))
                           (syntax-tests--prop-signature reference)))
            (let ((pos 1))
              (while (<= pos (point-max))
                (should (equal (syntax-tests--ppss-signature pos)
                               (with-current-buffer reference
                                 (syntax-tests--ppss-signature pos))))
                (setq pos (+ pos 7))))))
      (kill-buffer reference))))

(ert-deftest buffer-snapshot-syntax-properties-cons-after-prior-scan ()
  "A carried cons value survives a previous scan of another buffer.
This guards the parser-side table path against reusing `gl_state's
cached old value across buffers."
  (with-temp-buffer
    (insert "aa")
    (setq-local syntax-propertize--done (point-max))
    ;; A cons value means "use this syntax code globally here"; 4 is
    ;; Sopen, so each `a' opens a level.
    (put-text-property 1 3 'syntax-table '(4))
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      (dotimes (_ 2)
        (with-temp-buffer
          (insert "aa")
          (buffer-snapshot-apply-syntax-properties carrier)
          (should (= (nth 0 (syntax-ppss 2)) 1)))))))

(ert-deftest buffer-snapshot-syntax-properties-coalesces-adjacent-runs ()
  "Adjacent intervals with the same value become one captured entry."
  (with-temp-buffer
    (insert "abcdef\n")
    ;; Capture does not require a real propertize run, only that the
    ;; buffer is marked fully propertized.
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 1 3 'syntax-multiline t)
    (put-text-property 3 5 'syntax-multiline t)
    ;; Split the interval tree inside the run above.
    (put-text-property 2 4 'syntax-table '(1))
    (let* ((snapshot (buffer-snapshot))
           (properties
            (plist-get (buffer-snapshot-syntax-properties snapshot)
                       :properties))
           (multiline nil))
      (should (vectorp properties))
      (dotimes (i (length properties))
        (let ((p (aref properties i)))
          (when (eq (aref p 2) 'syntax-multiline)
            (push p multiline))))
      (should (= (length multiline) 1))
      (should (= (aref (car multiline) 0) 1))
      (should (= (aref (car multiline) 1) 5)))))

(ert-deftest buffer-snapshot-apply-syntax-properties-preserves-existing-properties ()
  "Applying to a buffer that already has properties keeps them."
  (with-temp-buffer
    (insert "abcdef\n")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 2 4 'syntax-table '(1))
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      (with-temp-buffer
        (insert "abcdef\n")
        (put-text-property 1 6 'face 'bold)
        (buffer-snapshot-apply-syntax-properties carrier)
        ;; The pre-existing face must survive: the direct tree build is
        ;; only allowed when the buffer has no properties at all.
        (should (eq (get-text-property 1 'face) 'bold))
        (should (eq (get-text-property 5 'face) 'bold))
        (should (equal (get-text-property 2 'syntax-table) '(1)))
        (should (equal (get-text-property 3 'syntax-table) '(1)))
        (should-not (get-text-property 5 'syntax-table))))))

(ert-deftest buffer-snapshot-apply-syntax-properties-edits-invalidate-table ()
  "A text change drops the parser-side syntax-property table."
  (with-temp-buffer
    (insert "0123456789abcdefghij")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 3 5 'syntax-table '(1))
    (put-text-property 8 12 'syntax-table '(6))
    ;; Overlap both table runs, to exercise segments that carry two
    ;; properties at once.
    (put-text-property 4 9 'syntax-multiline t)
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      (with-temp-buffer
        (insert "0123456789abcdefghij")
        (buffer-snapshot-apply-syntax-properties carrier)
        ;; The values live in the parser-side table, not in the interval
        ;; tree, so direct capture sees them but `get-text-property'
        ;; does not.
        (should (> (length (buffer-snapshot--syntax-properties)) 0))
        (should-not (get-text-property 3 'syntax-table))
        (should-not (get-text-property 4 'syntax-multiline))
        ;; Any text change invalidates the table: it described positions
        ;; in the text as it was when applied.
        (goto-char (point-min))
        (insert "XX")
        (should (= (length (buffer-snapshot--syntax-properties)) 0))))))

(ert-deftest buffer-snapshot-syntax-properties-follow-swapped-text ()
  "`buffer-swap-text' moves the parser-side table with the text."
  (with-temp-buffer
    (insert "aa")
    (setq-local syntax-propertize--done (point-max))
    ;; A cons value means "use this syntax code globally here"; 4 is
    ;; Sopen, so each `a' opens a level.
    (put-text-property 1 3 'syntax-table '(4))
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot)))
          (other (generate-new-buffer " *swap*")))
      (unwind-protect
          (with-temp-buffer
            (insert "aa")
            (buffer-snapshot-apply-syntax-properties carrier)
            (should (= (nth 0 (syntax-ppss 2)) 1))
            (with-current-buffer other
              (insert "xy"))
            (buffer-swap-text other)
            ;; The table described the text, so it left with it; the
            ;; buffer that received OTHER's text has no table.
            (should (= (length (buffer-snapshot--syntax-properties)) 0))
            (with-current-buffer other
              (should (> (length (buffer-snapshot--syntax-properties)) 0))
              (setq-local parse-sexp-lookup-properties t)
              (setq-local syntax-propertize-function nil)
              (setq-local syntax-propertize--done (point-max))
              (should (= (nth 0 (syntax-ppss 2)) 1))))
        (kill-buffer other)))))

(ert-deftest buffer-snapshot-apply-syntax-properties-nil ()
  "A nil carrier is a no-op."
  (with-temp-buffer
    (emacs-lisp-mode)
    (let ((fn syntax-propertize-function))
      (should-not (buffer-snapshot-apply-syntax-properties nil))
      (should (eq syntax-propertize-function fn)))))

;;; syntax-tests.el ends here.
