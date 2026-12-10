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

(declare-function make-thread "thread.c"
                  (function &optional name buffer-disposition isolated))
(declare-function thread-join "thread.c" (thread &optional timeout))
(declare-function channel-send "thread.c" (channel value))
(declare-function channel-receive "thread.c" (channel))
(declare-function make-channel "thread.c" ())
(declare-function vm-main-p "thread.c" ())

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

(ert-deftest buffer-snapshot-syntax-properties-narrowing-needs-full ()
  "Narrowing must not make a partly-propertized buffer look complete.
The snapshot text is the whole buffer, so capture must require
propertization through the widened end."
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert syntax-tests--snapshot-text)
    (let ((snapshot (buffer-snapshot)))
      ;; Pretend only the first five characters were propertized.
      (setq-local syntax-propertize--done 5)
      (save-restriction
        (narrow-to-region 1 5)
        ;; Before the fix this passed because `point-max' was 5 while
        ;; capture walked the widened interval tree.
        (should-not (buffer-snapshot-syntax-properties snapshot))
        (should-not (buffer-snapshot-syntax-properties snapshot t)))
      (setq-local syntax-propertize--done (point-max))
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
                ;; The parser-side table must answer the same reads as
                ;; the interval tree it was captured from.
                (should (equal (get-text-property pos 'syntax-table)
                               (with-current-buffer reference
                                 (get-text-property pos 'syntax-table))))
                (should (equal (get-text-property pos 'syntax-multiline)
                               (with-current-buffer reference
                                 (get-text-property pos 'syntax-multiline))))
                (should (equal (syntax-tests--ppss-signature pos)
                               (with-current-buffer reference
                                 (syntax-tests--ppss-signature pos))))
                (setq pos (+ pos 7))))))
      (kill-buffer reference))))

(ert-deftest buffer-snapshot-syntax-table-round-trip ()
  "A raw parser-side table carries exactly the same values as entries."
  (let ((reference (generate-new-buffer " *syntax-ref*"))
        (text nil)
        (entries nil)
        (raw nil))
    (unwind-protect
        (progn
          (with-current-buffer reference
            (emacs-lisp-mode)
            (insert syntax-tests--snapshot-text)
            (syntax-propertize (point-max))
            (setq text (buffer-substring-no-properties (point-min) (point-max)))
            (let ((snapshot (buffer-snapshot)))
              (setq entries (buffer-snapshot-syntax-properties snapshot)
                    raw (buffer-snapshot-syntax-properties snapshot t))))
          (should (vectorp (plist-get raw :table)))
          (should-not (plist-member raw :properties))
          (with-temp-buffer
            (emacs-lisp-mode)
            (insert text)
            (buffer-snapshot-apply-syntax-properties raw)
            ;; The fast path installs the captured vector itself.
            (should (eq (plist-get raw :table)
                        (buffer-snapshot--syntax-table)))
            (should (eq syntax-propertize-function nil))
            (should parse-sexp-lookup-properties)
            (should (equal (syntax-tests--prop-signature (current-buffer))
                           (syntax-tests--prop-signature reference)))
            (let ((pos 1))
              (while (<= pos (point-max))
                (should (equal (get-text-property pos 'syntax-table)
                               (with-current-buffer reference
                                 (get-text-property pos 'syntax-table))))
                (should (equal (get-text-property pos 'syntax-multiline)
                               (with-current-buffer reference
                                 (get-text-property pos 'syntax-multiline))))
                (should (equal (syntax-tests--ppss-signature pos)
                               (with-current-buffer reference
                                 (syntax-tests--ppss-signature pos))))
                (setq pos (+ pos 7))))
            ;; The entry path must produce the same table of values.
            (let ((raw-sig (syntax-tests--prop-signature (current-buffer))))
              (with-temp-buffer
                (emacs-lisp-mode)
                (insert text)
                (buffer-snapshot-apply-syntax-properties entries)
                (should (equal (syntax-tests--prop-signature
                                (current-buffer))
                               raw-sig))))))
      (kill-buffer reference))))

(ert-deftest buffer-snapshot-syntax-table-cross-thread ()
  "A raw table captured on the main thread installs in a worker thread.
The table is a shared, immutable Lisp vector, so the worker installs it
as is and answers parser queries from it without rebuilding it."
  (let ((reference (generate-new-buffer " *syntax-ref*"))
        (text nil)
        (raw nil)
        (expected nil))
    (unwind-protect
        (progn
          (with-current-buffer reference
            (emacs-lisp-mode)
            (insert syntax-tests--snapshot-text)
            (syntax-propertize (point-max))
            (setq text (buffer-substring-no-properties (point-min) (point-max)))
            (setq raw (buffer-snapshot-syntax-properties (buffer-snapshot) t))
            (setq expected
                  (let (sigs)
                    (let ((pos 1))
                      (while (<= pos (point-max))
                        (push (cons pos (syntax-tests--ppss-signature pos)) sigs)
                        (setq pos (+ pos 5))))
                    (nreverse sigs))))
          (let* ((result nil)
                 (table (plist-get raw :table))
                 (thread (make-thread
                          (lambda ()
                            (with-temp-buffer
                              (emacs-lisp-mode)
                              (insert text)
                              (buffer-snapshot-apply-syntax-properties raw)
                              (setq result
                                    (list
                                     ;; The captured vector itself was
                                     ;; installed, not a rebuild.
                                     (eq (buffer-snapshot--syntax-table)
                                         table)
                                     (let (sigs)
                                       (dolist (pair expected)
                                         (push (cons
                                                (car pair)
                                                (syntax-tests--ppss-signature
                                                 (car pair)))
                                               sigs))
                                       (nreverse sigs))))))
                          "carrier-apply")))
            (thread-join thread)
            (should (car result))
            (should (equal (nth 1 result) expected))))
      (kill-buffer reference))))

(ert-deftest buffer-snapshot-syntax-wire-round-trip ()
  "A wire carrier decodes to the same tables and parser results."
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert syntax-tests--snapshot-text)
    (syntax-propertize (point-max))
    (let* ((snapshot (buffer-snapshot))
           (text (buffer-substring-no-properties (point-min) (point-max)))
           (expected-props (syntax-tests--prop-signature (current-buffer)))
           (expected-ppss (syntax-tests--ppss-signature (point-max)))
           (wire (buffer-snapshot-syntax-properties-wire snapshot)))
      (should (equal (plist-get wire :complete) t))
      (should (stringp (plist-get wire :wire)))
      (with-temp-buffer
        (emacs-lisp-mode)
        (insert text)
        (buffer-snapshot-apply-syntax-properties wire)
        (should (equal (syntax-tests--prop-signature (current-buffer))
                       expected-props))
        (should (equal (syntax-tests--ppss-signature (point-max))
                       expected-ppss))
        ;; Applying a carrier marks the buffer fully propertized.
        (should-not syntax-propertize-function)))))

(ert-deftest buffer-snapshot-syntax-wire-rejects-garbage ()
  "A malformed wire carrier must signal instead of installing a table."
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t :wire "(buffer-snapshot-syntax-wire 99 [0 nil nil])")))
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t :wire "not a carrier")))
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t
          :wire "(buffer-snapshot-syntax-wire 1 [0 nil nil]) junk")))
  ;; A wire is data: `#.' must not evaluate even when the string is
  ;; attacker-controlled.
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t
          :wire "#.(setq buffer-snapshot-wire-pwned t)")))
  (should-not (boundp 'buffer-snapshot-wire-pwned)))

(ert-deftest buffer-snapshot-syntax-binary-round-trip ()
  "A binary carrier decodes to the same tables and parser results."
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert syntax-tests--snapshot-text)
    (syntax-propertize (point-max))
    (let* ((snapshot (buffer-snapshot))
           (text (buffer-substring-no-properties (point-min) (point-max)))
           (expected-props (syntax-tests--prop-signature (current-buffer)))
           (expected-ppss (syntax-tests--ppss-signature (point-max)))
           (raw (buffer-snapshot-syntax-properties snapshot t))
           (binary (buffer-snapshot-syntax-properties-binary snapshot)))
      (should (equal (plist-get binary :complete) t))
      (should (stringp (plist-get binary :binary)))
      ;; The compact wire decodes to exactly the directly captured table.
      (should (equal (buffer-snapshot--decode-syntax-binary
                      (plist-get binary :binary))
                     (plist-get raw :table)))
      ;; An all-nil table still has a well-formed, empty carrier.
      (should-not (buffer-snapshot--decode-syntax-binary
                   (buffer-snapshot--encode-syntax-table nil)))
      (with-temp-buffer
        (emacs-lisp-mode)
        (insert text)
        (buffer-snapshot-apply-syntax-properties binary)
        (should (equal (syntax-tests--prop-signature (current-buffer))
                       expected-props))
        (should (equal (syntax-tests--ppss-signature (point-max))
                       expected-ppss))
        (should-not syntax-propertize-function)))))

(ert-deftest buffer-snapshot-syntax-binary-rejects-garbage ()
  "A malformed binary carrier must signal instead of installing a table."
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t :binary "not a wire")))
  ;; Wrong magic.
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t
          :binary (unibyte-string ?W ?V ?B ?2 0 0 0 0 0 0 0 0))))
  ;; Truncated header.
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t :binary (unibyte-string ?W ?V ?B ?1))))
  ;; One segment, an empty dictionary, and a value index of zero.
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t
          :binary (unibyte-string ?W ?V ?B ?1
                                  1 0 0 0  0 0 0 0
                                  1 0 0))))
  ;; A trailing byte after an otherwise empty carrier.
  (should-error
   (buffer-snapshot-apply-syntax-properties
    (list :complete t
          :binary (unibyte-string ?W ?V ?B ?1
                                  0 0 0 0  0 0 0 0
                                  9))))
  ;; The encoder refuses values that the in-process form can carry.
  (should-error (buffer-snapshot--encode-syntax-table
                 (vector 1 "not encodable" nil))))

(ert-deftest buffer-snapshot-syntax-table-isolated-vm ()
  "A raw table captured in the main VM crosses into an isolated VM.
The worker must run with its own globals, install the same vector, and
answer parser queries exactly as the main VM does."
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert syntax-tests--snapshot-text)
    (syntax-propertize (point-max))
    (let* ((snapshot (buffer-snapshot))
           (text (buffer-substring-no-properties (point-min) (point-max)))
           (carrier (buffer-snapshot-syntax-properties snapshot t))
           (table (plist-get carrier :table))
           (expected
            (let (sigs)
              (let ((pos 1))
                (while (<= pos (point-max))
                  (push (cons pos (syntax-tests--ppss-signature pos)) sigs)
                  (setq pos (+ pos 7))))
              (nreverse sigs)))
           (req (make-channel))
           (out (make-channel))
           (worker
            (make-thread
             (lambda ()
               (let ((msg (channel-receive req)))
                 (with-temp-buffer
                   (emacs-lisp-mode)
                   (insert (nth 0 msg))
                   (buffer-snapshot-apply-syntax-properties (nth 1 msg))
                   (channel-send
                    out
                    (list (vm-main-p)
                          (eq (buffer-snapshot--syntax-table) (nth 2 msg))
                          (let (sigs)
                            (dolist (pair (nth 3 msg))
                              (push (cons (car pair)
                                          (syntax-tests--ppss-signature
                                           (car pair)))
                                    sigs))
                            (nreverse sigs)))))))
             "carrier-isolated" nil t)))
      (channel-send req (list text carrier table expected))
      (let ((result (channel-receive out)))
        (thread-join worker)
        ;; The worker really ran in an isolated VM, saw the same vector
        ;; object, and produced identical parser state.
        (should-not (nth 0 result))
        (should (nth 1 result))
        (should (equal (nth 2 result) expected))))))

(ert-deftest buffer-snapshot-syntax-table-falls-back ()
  "A raw table applied to a non-pristine buffer uses the entry path."
  (with-temp-buffer
    (insert "abcdefghij")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 3 6 'syntax-table '(1))
    (let ((raw (buffer-snapshot-syntax-properties (buffer-snapshot) t)))
      (should (vectorp (plist-get raw :table)))
      (with-temp-buffer
        (insert "abcdefghij")
        (put-text-property 1 10 'face 'bold)
        (buffer-snapshot-apply-syntax-properties raw)
        ;; Pre-existing properties survive, and the values are applied.
        (should (eq (get-text-property 1 'face) 'bold))
        (should (equal (get-text-property 3 'syntax-table) '(1)))
        (should (equal (get-text-property 5 'syntax-table) '(1)))
        (should-not (get-text-property 6 'syntax-table))
        (should (equal (get-text-property 3 'face) 'bold))))))

(ert-deftest buffer-snapshot-syntax-table-indirect-shares-base ()
  "An indirect buffer's raw table is its base's vector."
  (with-temp-buffer
    (insert "abcdef")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 2 4 'syntax-table '(1))
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      (with-temp-buffer
        (insert "abcdef")
        (buffer-snapshot-apply-syntax-properties carrier)
        (let ((base (current-buffer))
              (indirect nil)
              (base-table (buffer-snapshot--syntax-table)))
          (unwind-protect
              (progn
                (setq indirect (make-indirect-buffer base " *indirect-raw*"))
                (with-current-buffer indirect
                  (should (eq (buffer-snapshot--syntax-table) base-table))))
            (when (buffer-live-p indirect)
              (kill-buffer indirect))))))))

(ert-deftest buffer-snapshot-apply-syntax-properties-error-path-cleans-up ()
  "A signalling modification hook must not leave a partial table behind.
The C apply function allocates its temporaries before running the
before-change hooks; the regression this guards is a leak (and, on the
fast path, a stale or half-built table) when those hooks unwind."
  (with-temp-buffer
    (insert "abcdef")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 2 4 'syntax-table '(1))
    (let ((entries (buffer-snapshot-syntax-properties (buffer-snapshot)))
          (raw (buffer-snapshot-syntax-properties (buffer-snapshot) t)))
      (dolist (carrier (list entries raw))
        (with-temp-buffer
          (insert "abcdef")
          (let ((calls 0))
            (dotimes (_ 25)
              (let ((before-change-functions
                     (list (lambda (&rest _)
                             (setq calls (1+ calls))
                             (error "before-change boom")))))
                (should-error
                 (buffer-snapshot-apply-syntax-properties carrier))))
            (should (= calls 25))
            ;; Nothing was installed, and no partial property tree was
            ;; left behind by the aborted batch.
            (should-not (buffer-snapshot--syntax-table))
            (should (= (length (buffer-snapshot--syntax-properties)) 0))
            (should-not (get-text-property 2 'syntax-table)))
          ;; The same buffer accepts a clean apply afterwards, so the
          ;; aborted attempts did not corrupt its state.
          (buffer-snapshot-apply-syntax-properties carrier)
          (should (equal (get-text-property 2 'syntax-table) '(1))))
        ;; A malformed entry signals without installing anything.
        (with-temp-buffer
          (insert "abcdef")
          (should-error
           (buffer-snapshot--apply-syntax-properties
            (vector (vector 1 2 'syntax-table))))
          (should (= (length (buffer-snapshot--syntax-properties)) 0)))))))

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

(ert-deftest buffer-snapshot-apply-syntax-properties-read-api ()
  "Text-property reads see values carried in the parser-side table."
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
        (should (> (length (buffer-snapshot--syntax-properties)) 0))
        ;; get-text-property, get-char-property, text-properties-at.
        (should (equal (get-text-property 3 'syntax-table) '(1)))
        (should-not (get-text-property 3 'syntax-multiline))
        (should (eq (get-text-property 4 'syntax-multiline) t))
        (should (eq (get-text-property 5 'syntax-multiline) t))
        (should (equal (get-text-property 8 'syntax-table) '(6)))
        (should-not (get-text-property 11 'syntax-multiline))
        (should-not (get-text-property 1 'syntax-table))
        (should-not (get-text-property (point-max) 'syntax-table))
        (let ((plist (text-properties-at 4)))
          (should (equal (plist-get plist 'syntax-table) '(1)))
          (should (eq (plist-get plist 'syntax-multiline) t)))
        (should-not (text-properties-at 2))
        (should (equal (get-char-property 3 'syntax-table) '(1)))
        ;; Forward and backward scanners.
        (should (= (next-single-property-change 1 'syntax-table) 3))
        (should (= (next-single-property-change 3 'syntax-table) 5))
        (should (= (next-single-property-change 5 'syntax-table) 8))
        (should (= (next-single-property-change 8 'syntax-table) 12))
        (should-not (next-single-property-change 12 'syntax-table))
        (should (= (previous-single-property-change 8 'syntax-table) 5))
        (should (= (previous-single-property-change 5 'syntax-table) 3))
        (should-not (previous-single-property-change 3 'syntax-table))
        (should (= (next-property-change 1) 3))
        (should (= (next-property-change 3) 4))
        (should (= (next-property-change 4) 5))
        (should (= (next-property-change 5) 8))
        (should (= (next-property-change 8) 9))
        (should (= (next-property-change 9) 12))
        (should-not (next-property-change 12))
        (should (= (previous-property-change 13) 12))
        (should (= (previous-property-change 12) 9))
        (should (= (previous-property-change 9) 8))
        (should (= (previous-property-change 8) 5))
        (should-not (previous-property-change 3))
        ;; Range queries.  Values are compared with `eq', so use the
        ;; objects the buffer actually holds.
        (let ((v1 (get-text-property 3 'syntax-table))
              (v6 (get-text-property 8 'syntax-table)))
          (should (equal v1 '(1)))
          (should (equal v6 '(6)))
          (should (= (text-property-any 1 21 'syntax-table v6) 8))
          (should (= (text-property-any 1 21 'syntax-table nil) 1))
          (should (= (text-property-any 4 6 'syntax-table v1) 4))
          (should-not (text-property-any 3 5 'syntax-table v6))
          (should-not (text-property-not-all 3 5 'syntax-table v1))
          (should (= (text-property-not-all 3 6 'syntax-table v1) 5))
          (should (= (text-property-not-all 1 21 'syntax-table v1) 1)))))))

(defun syntax-tests--plist-signature (plist)
  "PLIST as an order-independent list of (KEY . VALUE) pairs."
  (let (out)
    (while plist
      (push (cons (car plist) (cadr plist)) out)
      (setq plist (cddr plist)))
    (sort out (lambda (a b)
                (string< (symbol-name (car a)) (symbol-name (car b)))))))

(ert-deftest buffer-snapshot-apply-syntax-properties-read-api-matches-intervals ()
  "Every text-property read agrees between the table and the intervals."
  (with-temp-buffer
    (insert "0123456789abcdefghij")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 3 5 'syntax-table '(1))
    (put-text-property 8 12 'syntax-table '(6))
    (put-text-property 4 9 'syntax-multiline t)
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot)))
          (table-buf (generate-new-buffer " *table-read*"))
          (tree-buf (generate-new-buffer " *tree-read*")))
      (unwind-protect
          (progn
            (dolist (buf (list table-buf tree-buf))
              (with-current-buffer buf
                (insert "0123456789abcdefghij")))
            (with-current-buffer table-buf
              (buffer-snapshot-apply-syntax-properties carrier)
              (should (> (length (buffer-snapshot--syntax-properties)) 0)))
            (with-current-buffer tree-buf
              ;; NO-FAST writes real intervals.
              (buffer-snapshot--apply-syntax-properties
               (plist-get carrier :properties) 0 t))
            (let ((end (with-current-buffer table-buf (point-max)))
                  (v1 (with-current-buffer tree-buf
                        (get-text-property 3 'syntax-table)))
                  (v6 (with-current-buffer tree-buf
                        (get-text-property 8 'syntax-table))))
              (dotimes (i end)
                (let ((pos (1+ i)))
                  (dolist (prop '(syntax-table syntax-multiline))
                    (should (equal (with-current-buffer table-buf
                                     (get-text-property pos prop))
                                   (with-current-buffer tree-buf
                                     (get-text-property pos prop))))
                    (should (equal (with-current-buffer table-buf
                                     (get-char-property pos prop))
                                   (with-current-buffer tree-buf
                                     (get-char-property pos prop))))
                    (should (equal (with-current-buffer table-buf
                                     (get-char-property-and-overlay pos prop))
                                   (with-current-buffer tree-buf
                                     (get-char-property-and-overlay pos prop)))))
                  (should (equal (with-current-buffer table-buf
                                   (syntax-tests--plist-signature
                                    (text-properties-at pos)))
                                 (with-current-buffer tree-buf
                                   (syntax-tests--plist-signature
                                    (text-properties-at pos))))))
                (let ((pos (1+ i)))
                  (dolist (limit (list nil (min (1+ pos) end) end))
                    (should (equal (with-current-buffer table-buf
                                     (next-property-change pos nil limit))
                                   (with-current-buffer tree-buf
                                     (next-property-change pos nil limit))))
                    (should (equal (with-current-buffer table-buf
                                     (previous-property-change pos nil limit))
                                   (with-current-buffer tree-buf
                                     (previous-property-change pos nil limit))))
                    (should (equal (with-current-buffer table-buf
                                     (next-char-property-change pos limit))
                                   (with-current-buffer tree-buf
                                     (next-char-property-change pos limit))))
                    (should (equal (with-current-buffer table-buf
                                     (previous-char-property-change pos limit))
                                   (with-current-buffer tree-buf
                                     (previous-char-property-change pos limit))))
                    (dolist (prop '(syntax-table syntax-multiline))
                      (should (equal (with-current-buffer table-buf
                                       (next-single-property-change
                                        pos prop nil limit))
                                     (with-current-buffer tree-buf
                                       (next-single-property-change
                                        pos prop nil limit))))
                      (should (equal (with-current-buffer table-buf
                                       (previous-single-property-change
                                        pos prop nil limit))
                                     (with-current-buffer tree-buf
                                       (previous-single-property-change
                                        pos prop nil limit)))))))
                (should (equal (with-current-buffer table-buf
                                 (next-property-change (1+ i) nil t))
                               (with-current-buffer tree-buf
                                 (next-property-change (1+ i) nil t))))
                ;; Range queries.
                (dolist (range (list (cons 1 end) (cons 3 5) (cons 4 9)
                                     (cons 5 8) (cons 2 end) (cons 9 4)))
                  (dolist (value (list nil t v1 v6))
                    (dolist (prop '(syntax-table syntax-multiline))
                      (should (equal (with-current-buffer table-buf
                                       (text-property-any
                                        (car range) (cdr range) prop value))
                                     (with-current-buffer tree-buf
                                       (text-property-any
                                        (car range) (cdr range) prop value))))
                      (should (equal (with-current-buffer table-buf
                                       (text-property-not-all
                                        (car range) (cdr range) prop value))
                                     (with-current-buffer tree-buf
                                       (text-property-not-all
                                        (car range) (cdr range) prop value)))))))
              ;; An empty range returns nil from both representations,
              ;; even outside the buffer: the interval path reports no
              ;; interval before it checks bounds.
              (dolist (range (list (cons 1 1) (cons end end) (cons 100 100)))
                (dolist (prop '(syntax-table syntax-multiline))
                  (dolist (value (list nil t))
                    (should (equal (with-current-buffer table-buf
                                     (text-property-any (car range)
                                                        (cdr range)
                                                        prop value))
                                   (with-current-buffer tree-buf
                                     (text-property-any (car range)
                                                        (cdr range)
                                                        prop value))))
                    (should (equal (with-current-buffer table-buf
                                     (text-property-not-all (car range)
                                                            (cdr range)
                                                            prop value))
                                   (with-current-buffer tree-buf
                                     (text-property-not-all (car range)
                                                            (cdr range)
                                                            prop value)))))))
              ;; Narrowing bounds the scans, but the character at the
              ;; narrowed end still reads its properties.
              (dolist (buf (list table-buf tree-buf))
                (with-current-buffer buf
                  (narrow-to-region 4 9)))
              (dotimes (i 6)
                (let ((pos (+ 4 i)))
                  (dolist (prop '(syntax-table syntax-multiline))
                    (should (equal (with-current-buffer table-buf
                                     (get-text-property pos prop))
                                   (with-current-buffer tree-buf
                                     (get-text-property pos prop))))
                    (should (equal (with-current-buffer table-buf
                                     (syntax-tests--plist-signature
                                      (text-properties-at pos)))
                                   (with-current-buffer tree-buf
                                     (syntax-tests--plist-signature
                                      (text-properties-at pos)))))
                    (dolist (limit (list nil 6 9))
                      (should (equal (with-current-buffer table-buf
                                       (next-single-property-change
                                        pos prop nil limit))
                                     (with-current-buffer tree-buf
                                       (next-single-property-change
                                        pos prop nil limit))))
                      (should (equal (with-current-buffer table-buf
                                       (previous-single-property-change
                                        pos prop nil limit))
                                     (with-current-buffer tree-buf
                                       (previous-single-property-change
                                        pos prop nil limit)))))))
              (dolist (buf (list table-buf tree-buf))
                (with-current-buffer buf
                  (widen)))
              ;; Copying text does not carry the table values: the
              ;; documented difference from the interval representation.
              (with-current-buffer table-buf
                (let ((s (buffer-substring 3 5)))
                  (should-not (get-text-property 0 'syntax-table s))))))
        (kill-buffer table-buf)
        (kill-buffer tree-buf)))))))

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
        (should (equal (get-text-property 3 'syntax-table) '(1)))
        ;; Any text change invalidates the table: it described positions
        ;; in the text as it was when applied.
        (goto-char (point-min))
        (insert "XX")
        (should (= (length (buffer-snapshot--syntax-properties)) 0))
        (should-not (get-text-property 5 'syntax-table))
        (should-not (get-text-property 6 'syntax-multiline))
        (should-not (text-properties-at 5))))))

(ert-deftest buffer-snapshot-apply-syntax-properties-property-edit-drops-table ()
  "Modifying text properties drops the parser-side table."
  (with-temp-buffer
    (insert "abcdef")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 1 3 'syntax-table '(1))
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      (with-temp-buffer
        (insert "abcdef")
        (buffer-snapshot-apply-syntax-properties carrier)
        (should (equal (get-text-property 1 'syntax-table) '(1)))
        (put-text-property 1 2 'face 'bold)
        ;; The interval tree is authoritative now; the carried syntax
        ;; values were not copied into it.
        (should (= (length (buffer-snapshot--syntax-properties)) 0))
        (should (eq (get-text-property 1 'face) 'bold))
        (should-not (get-text-property 1 'syntax-table))))))

(ert-deftest buffer-snapshot-apply-syntax-properties-removal-clears-table ()
  "Removing properties drops the table even though it holds the values."
  (with-temp-buffer
    (insert "abcdef")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 1 3 'syntax-table '(1))
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      (dolist (edit (list (lambda ()
                            (remove-text-properties
                             1 3 '(syntax-table nil)))
                          (lambda ()
                            (remove-list-of-text-properties
                             1 3 '(syntax-table)))
                          (lambda ()
                            (set-text-properties 1 3 nil))))
        (with-temp-buffer
          (insert "abcdef")
          (buffer-snapshot-apply-syntax-properties carrier)
          (should (equal (get-text-property 1 'syntax-table) '(1)))
          (funcall edit)
          ;; The table is indexed by text positions and does not live in
          ;; the interval tree, so a property edit must drop it.
          (should (= (length (buffer-snapshot--syntax-properties)) 0))
          (should-not (get-text-property 1 'syntax-table)))))))

(ert-deftest buffer-snapshot-apply-syntax-properties-indirect-edit-drops-base ()
  "A property edit through an indirect buffer drops the base's table."
  (with-temp-buffer
    (insert "abcdef")
    (setq-local syntax-propertize--done (point-max))
    (put-text-property 1 3 'syntax-table '(1))
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      ;; Apply to a fresh buffer, so the fast path really installs the
      ;; parser-side table rather than the fallback interval path.
      (with-temp-buffer
        (insert "abcdef")
        (buffer-snapshot-apply-syntax-properties carrier)
        (should (> (length (buffer-snapshot--syntax-properties)) 0))
        (let ((base (current-buffer))
              (indirect nil))
          (unwind-protect
              (progn
                (setq indirect (make-indirect-buffer base " *indirect-edit*"))
                (with-current-buffer indirect
                  (put-text-property 1 2 'face 'bold))
                (with-current-buffer base
                  ;; The edit touched the shared text, hence the base's
                  ;; table.
                  (should (= (length (buffer-snapshot--syntax-properties)) 0))
                  (should-not (get-text-property 1 'syntax-table))))
            (when (buffer-live-p indirect)
              (kill-buffer indirect))))))))

(ert-deftest buffer-snapshot-apply-syntax-properties-indirect-inherits-reads ()
  "An indirect buffer reads the base buffer's parser-side table."
  (with-temp-buffer
    (insert "abcdef")
    (setq-local syntax-propertize--done (point-max))
    ;; 2..3 opens a level; 1..2 is multiline.
    (put-text-property 2 4 'syntax-table '(4))
    (put-text-property 1 3 'syntax-multiline t)
    (let ((carrier (buffer-snapshot-syntax-properties (buffer-snapshot))))
      (with-temp-buffer
        (insert "abcdef")
        (buffer-snapshot-apply-syntax-properties carrier)
        (let ((base (current-buffer))
              (indirect nil))
          (unwind-protect
              (progn
                (setq indirect (make-indirect-buffer base " *indirect-read*"))
                (with-current-buffer indirect
                  (should (equal (get-text-property 2 'syntax-table) '(4)))
                  (should (eq (get-text-property 2 'syntax-multiline) t))
                  (should (equal (plist-get (text-properties-at 2)
                                            'syntax-table)
                                 '(4)))
                  (should (= (next-single-property-change
                              1 'syntax-table)
                             2))
                  (should (= (previous-single-property-change
                              3 'syntax-table)
                             2))
                  (should (= (next-single-property-change
                              2 'syntax-multiline)
                             3))
                  ;; `text-property-any' compares values with `eq', so
                  ;; pass the very object that was carried.
                  (let ((value (get-text-property 2 'syntax-table)))
                    (should (equal value '(4)))
                    (should (= (text-property-any 1 6 'syntax-table value)
                               2))
                    (should (= (text-property-not-all
                                1 6 'syntax-table value)
                               1)))
                  (narrow-to-region 2 5)
                  (should (equal (get-text-property 2 'syntax-table) '(4)))
                  (widen)
                  (setq-local parse-sexp-lookup-properties t)
                  (setq-local syntax-propertize-function nil)
                  (setq-local syntax-propertize--done (point-max))
                  (should (= (nth 0 (syntax-ppss 4)) 2))))
            (when (buffer-live-p indirect)
              (kill-buffer indirect))))))))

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
              (should (equal (get-text-property 1 'syntax-table) '(4)))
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
