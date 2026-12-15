;;; egwalk_checkcoderope.el --- coding-system region checks via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 340 (M1 wiring).
;; Ffind_coding_systems_region_internal and
;; Fcheck_coding_systems_region walk a copy-out of
;; the region span (buffer_rope_substring_bytes)
;; instead of BYTE_POS_ADDR over the gap; the
;; charset_map_loaded recompute now refreshes from
;; the copy.  Bench: results probed pre-change
;; (check alists, find list length/membership,
;; exclude arg, subrange/empty/gap-inside, string
;; args, ascii/unibyte early returns, large region);
;; unencodable-char-position as unchanged control.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(with-temp-buffer
  (insert "caf" #xE9 " " #x20AC "x\n")
  (egr--check "chkcoderope-latin1" '((iso-latin-1 6))
              (check-coding-systems-region (point-min) (point-max)
                                           '(iso-latin-1 utf-8)))
  (egr--check "chkcoderope-utf8only" nil
              (check-coding-systems-region (point-min) (point-max) '(utf-8)))
  (egr--check "chkcoderope-2codings" '((iso-latin-1 6) (ascii 4 6))
              (check-coding-systems-region (point-min) (point-max)
                                           '(iso-latin-1 ascii)))
  (egr--check "chkcoderope-sub" nil
              (check-coding-systems-region 1 4 '(iso-latin-1)))
  (egr--check "chkcoderope-empty" nil
              (check-coding-systems-region 2 2 '(iso-latin-1)))
  (goto-char 4)
  (egr--check "chkcoderope-gapinside" '((iso-latin-1 6))
              (check-coding-systems-region (point-min) (point-max)
                                           '(iso-latin-1 utf-8)))
  (let ((lst (find-coding-systems-region-internal (point-min) (point-max))))
    (egr--check "chkcoderope-findlen" 38 (length lst))
    (egr--check "chkcoderope-findutf8" t (and (memq 'utf-8 lst) t))
    (egr--check "chkcoderope-findlatin1" nil
                (and (memq 'iso-latin-1 lst) t))
    (egr--check "chkcoderope-findraw" t (and (memq 'raw-text lst) t)))
  (let ((lst (find-coding-systems-region-internal (point-min) (point-max)
                                                  '(utf-8))))
    (egr--check "chkcoderope-findexcllen" 37 (length lst))
    (egr--check "chkcoderope-findexcl" nil (and (memq 'utf-8 lst) t)))
  (egr--check "chkcoderope-findsub" t
              (find-coding-systems-region-internal 1 4))
  (egr--check "chkcoderope-findstrlen" 38
              (length (find-coding-systems-region-internal
                       (concat "caf" (string #xE9) " " (string #x20AC) "x\n")
                       nil)))
  (egr--check "chkcoderope-str" '((iso-latin-1 5))
              (check-coding-systems-region
               (concat "caf" (string #xE9) " " (string #x20AC)) nil
               '(iso-latin-1 utf-8)))
  (egr--check "chkcoderope-unenc" 6
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1))
  (egr--check "chkcoderope-unenccount" '(6)
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1 2)))

(with-temp-buffer
  (insert "plain ascii\n")
  (egr--check "chkcoderope-ascii-find" t
              (find-coding-systems-region-internal (point-min) (point-max)))
  (egr--check "chkcoderope-ascii-chk" nil
              (check-coding-systems-region (point-min) (point-max)
                                           '(iso-latin-1))))

(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert (string-as-unibyte (concat "caf" (string #xE9) "\n")))
  (egr--check "chkcoderope-uni-find" t
              (find-coding-systems-region-internal (point-min) (point-max)))
  (egr--check "chkcoderope-uni-chk" nil
              (check-coding-systems-region (point-min) (point-max)
                                           '(iso-latin-1))))

(with-temp-buffer
  (let ((i 0))
    (while (< i 500)
      (insert "a" #xE9 " " #x20AC "b")
      (setq i (1+ i))))
  (egr--check "chkcoderope-large-unenc3" '(4 9 14)
              (unencodable-char-position (point-min) (point-max) 'iso-latin-1 3))
  (egr--check "chkcoderope-large-findlen" 38
              (length (find-coding-systems-region-internal
                       (point-min) (point-max))))
  (let ((res (car (check-coding-systems-region (point-min) (point-max)
                                               '(iso-latin-1)))))
    (egr--check "chkcoderope-large-chkcoding" 'iso-latin-1 (car res))
    (egr--check "chkcoderope-large-chkpos1" 4 (cadr res))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
