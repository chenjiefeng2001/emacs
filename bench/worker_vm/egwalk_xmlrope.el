;;; egwalk_xmlrope.el --- libxml parse reads via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 346 (M1 wiring).
;; parse_region (xml.c) hands libxml a copy-out of
;; the span (buffer_rope_substring_bytes) instead of
;; BYTE_POS_ADDR over the gap.  Bench: DOMs probed
;; pre-change on a libxml build (simple/attrs,
;; subregion, gap-inside, malformed, empty, comments
;; kept/discarded, HTML mode, 500-element region,
;; multibyte text).  Skips (passes) when libxml is
;; unavailable (main sweep build has no libxml;
;; verified on the libxml build this section was
;; developed against).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(when (and (fboundp 'libxml-available-p) (libxml-available-p))
  (with-temp-buffer
    (insert "<root><a>hi</a><b x=\"1\">caf" #xE9 "</b></root>")
    (egr--check "xmlrope-simple"
                (list 'root nil '(a nil "hi")
                      (list 'b '((x . "1")) (concat "caf" (string #xE9))))
                (libxml-parse-xml-region (point-min) (point-max))))
  (with-temp-buffer
    (insert "junk<root><a>1 &amp; 2</a></root>trailer")
    (egr--check "xmlrope-sub" '(root nil (a nil "1 & 2"))
                (libxml-parse-xml-region 5 34)))
  (with-temp-buffer
    (insert "<root><a>hi</a></root>")
    (goto-char 8)
    (egr--check "xmlrope-gap" '(root nil (a nil "hi"))
                (libxml-parse-xml-region (point-min) (point-max))))
  (with-temp-buffer
    (insert "<root><unclosed>")
    (egr--check "xmlrope-malformed" nil
                (libxml-parse-xml-region (point-min) (point-max))))
  (with-temp-buffer
    (egr--check "xmlrope-empty" nil
                (libxml-parse-xml-region (point-min) (point-max))))
  (with-temp-buffer
    (insert "<root><!-- note --><a/></root>")
    (egr--check "xmlrope-comment" '(root nil (comment nil " note ") (a nil))
                (libxml-parse-xml-region (point-min) (point-max))))
  (with-temp-buffer
    (insert "<!-- top --><root><a/></root>")
    (egr--check "xmlrope-topcomment"
                '(top nil (comment nil " top ") (root nil (a nil)))
                (libxml-parse-xml-region (point-min) (point-max)))
    (egr--check "xmlrope-topdiscard" '(root nil (a nil))
                (libxml-parse-xml-region (point-min) (point-max) nil t)))
  (with-temp-buffer
    (insert "<p>hi<br>there")
    (egr--check "xmlrope-html" '(html nil (body nil (p nil "hi" (br nil) "there")))
                (libxml-parse-html-region)))
  (with-temp-buffer
    (insert "<r>" #x20AC #xE9 "</r>")
    (egr--check "xmlrope-mb" (list 'r nil (string #x20AC #xE9))
                (libxml-parse-xml-region (point-min) (point-max))))
  (with-temp-buffer
    (let ((i 0))
      (insert "<root>")
      (while (< i 500)
        (insert "<i n=\"" (number-to-string i) "\">t" (number-to-string i) "</i>")
        (setq i (1+ i)))
      (insert "</root>"))
    (let ((dom (libxml-parse-xml-region (point-min) (point-max))))
      (egr--check "xmlrope-large-len" 500 (length (cddr dom)))
      (egr--check "xmlrope-large-first" '(i ((n . "0")) "t0")
                  (car (cddr dom)))
      (egr--check "xmlrope-large-last" '(i ((n . "499")) "t499")
                  (car (last (cddr dom)))))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
