;;; carry_props_check.el --- verify syntax-property carry  -*- lexical-binding: t; -*-
;;
;; Black-box check for `buffer-snapshot-syntax-properties' and
;; `buffer-snapshot-apply-syntax-properties' (lisp/emacs-lisp/syntax.el),
;; the property-carry half of WORKER_VM.md section 11.3 option A.
;;
;; It propertizes a source buffer, captures the properties, applies them
;; to a fresh buffer holding the same text, and then requires that
;;
;;   1. every position has the same `syntax-table' and `syntax-multiline'
;;      properties, both through direct capture and through
;;      `get-text-property', and
;;   2. `syntax-ppss' agrees at every sampled position.
;;
;; Two texts are checked: the synthetic 100k-line consumer text (which
;; carries no properties at all) and a construct-heavy text (thousands
;; of properties).  Runs under --batch; it checks values, not timing.
;;
;; Exit status 0 means both texts passed.  Run:
;;   emacs -Q --batch -l bench/worker_vm/carry_props_check.el

;;; Code:

(require 'cl-lib)

(defun cpc-emit (fmt &rest args)
  (princ (apply #'format fmt args))
  (terpri))

(defun cpc-build-plain (n)
  (dotimes (i n)
    (insert (format "(defun f%d (x) \"doc %d\" (+ x %d))\n" i i i))))

(defun cpc-build-heavy (n)
  "Text with many constructs that `elisp-mode-syntax-propertize' marks."
  (dotimes (i n)
    (insert (format "(setq a%d '#s(hash-table data (k %d)))\n" i i))
    (insert (format "(setq b%d #&%d\"\\377\")\n" i (1+ (% i 8))))
    (insert (format "(setq c%d #^^[1 2 %d])\n" i i))
    (insert (format "(setq d%d (list ?\\N{LATIN SMALL LETTER A} %d))\n" i i))
    (insert (format "(setq e%d '(|x| ,@(list %d)))\n" i i))
    (insert (format "(defun g%d (x) \"multi\nline %d\" (+ x %d))\n" i i i))))

(defun cpc-prop-signature (buffer)
  "Sorted list of the syntax properties captured from BUFFER.
Works for interval-based buffers and for parser-side tables."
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

(defun cpc-find-prop-mismatch (a b)
  "Return nil if A and B carry the same syntax properties, else both lists."
  (let ((sa (cpc-prop-signature a))
        (sb (cpc-prop-signature b)))
    (unless (equal sa sb)
      (list sa sb))))

(defun cpc-find-read-mismatch (a b)
  "Return the first position where the text-property reads of A and B differ.
Checks `get-text-property', which must answer from the parser-side
table just as it does from the interval tree."
  (with-current-buffer a
    (save-restriction
      (widen)
      (let ((pos (point-min)) (mismatch nil))
        (while (and (<= pos (point-max)) (not mismatch))
          (dolist (prop '(syntax-table syntax-multiline))
            (let ((va (get-text-property pos prop))
                  (vb (with-current-buffer b
                        (get-text-property pos prop))))
              (unless (equal va vb)
                (setq mismatch (list pos prop va vb)))))
          (setq pos (1+ pos)))
        mismatch))))

(defun cpc-ppss-signature (pos)
  "Semantic fields of `syntax-ppss' at POS: depth, string, comment, start."
  (let ((s (syntax-ppss pos)))
    (list (nth 0 s) (nth 3 s) (nth 4 s) (nth 8 s))))

(defun cpc-find-ppss-mismatch (a b step)
  (with-current-buffer a
    (save-restriction
      (widen)
      (let ((pos 1) (mismatch nil) (n 0))
        (while (and (<= pos (point-max)) (not mismatch))
          (let ((sa (cpc-ppss-signature pos)))
            (setq n (1+ n))
            (unless (equal sa
                           (with-current-buffer b
                             (cpc-ppss-signature pos)))
              (setq mismatch (list pos sa
                                   (with-current-buffer b
                                     (cpc-ppss-signature pos))))))
          (setq pos (+ pos step)))
        (cons n mismatch)))))

(defun cpc-check (name builder n expect-props &optional raw wire)
  (let ((main (generate-new-buffer " *cpc-main*"))
        (work (generate-new-buffer " *cpc-work*"))
        (ok t))
    (unwind-protect
        (progn
          (with-current-buffer main
            (emacs-lisp-mode)
            (funcall builder n)
            (let ((chars (point-max)))
              ;; Propertize the whole buffer exactly as redisplay would.
              (car (syntax-ppss (point-max)))
              (let* ((snapshot (buffer-snapshot))
                     (carrier (if wire
                                  (buffer-snapshot-syntax-properties-wire
                                   snapshot)
                                (buffer-snapshot-syntax-properties
                                 snapshot raw)))
                     (text (buffer-substring-no-properties (point-min)
                                                           (point-max))))
                (with-current-buffer work
                  (emacs-lisp-mode)
                  (insert text)
                  (buffer-snapshot-apply-syntax-properties carrier)
                  ;; The parser-side table and the values it points to
                  ;; must remain reachable across a collection.
                  (when (fboundp 'igc--collect) (igc--collect)))
                (let* ((payload (cond (wire
                                       (buffer-snapshot--decode-syntax-wire
                                        (plist-get carrier :wire)))
                                      (raw (plist-get carrier :table))
                                      (t (plist-get carrier :properties))))
                       (tablep (or raw wire))
                       (nprops (if tablep
                                   (/ (length payload) 3)
                                 (length payload)))
                       (pm (cpc-find-prop-mismatch main work))
                       (rm (cpc-find-read-mismatch main work))
                       (pp (cpc-find-ppss-mismatch main work 37)))
                  (cpc-emit "%s%s: chars=%d %s=%d carried=%s prop_mismatch=%S read_mismatch=%S ppss_n=%d ppss_mismatch=%S"
                            name (cond (wire "/wire") (raw "/raw") (t ""))
                            chars (if tablep "segs" "props") nprops
                            (if carrier "yes" "no")
                            pm rm (car pp) (cdr pp))
                  (when (and raw carrier (vectorp payload))
                    (with-current-buffer work
                      (unless (eq payload
                                  (buffer-snapshot--syntax-table))
                        (cpc-emit "%s/raw: table was rebuilt" name)
                        (setq ok nil))))
                  (when (and wire carrier)
                    ;; The wire decodes to a fresh table; it must still be
                    ;; structurally the same as a direct capture.
                    (with-current-buffer main
                      (unless (equal payload (buffer-snapshot--syntax-table))
                        (cpc-emit "%s/wire: decoded table differs" name)
                        (setq ok nil))))
                  (unless (and carrier (null pm) (null rm) (null (cdr pp))
                               (or (not expect-props) (> nprops 0)))
                    (setq ok nil)))))))
      (kill-buffer main)
      (kill-buffer work))
    ok))

(let ((plain (cpc-check "plain" #'cpc-build-plain 2000 nil))
      (heavy (cpc-check "heavy" #'cpc-build-heavy 500 t))
      (plain-raw (cpc-check "plain" #'cpc-build-plain 2000 nil t))
      (heavy-raw (cpc-check "heavy" #'cpc-build-heavy 500 t t))
      (plain-wire (cpc-check "plain" #'cpc-build-plain 2000 nil nil t))
      (heavy-wire (cpc-check "heavy" #'cpc-build-heavy 500 t nil t)))
  (cpc-emit "RESULT %s"
            (if (and plain heavy plain-raw heavy-raw plain-wire heavy-wire)
                "PASS" "FAIL"))
  (kill-emacs (if (and plain heavy plain-raw heavy-raw plain-wire heavy-wire)
                  0 1)))

;;; carry_props_check.el ends here
