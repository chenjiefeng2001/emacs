;;; egwalk_eolpin.el --- observable semantics of EOL conversion on decode -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 452.  Pins the behaviour of the mac/dos EOL
;; conversion during buffer decoding: converted text bytes, mirror
;; consistency (snapshot text equals buffer text), the string
;; destination path, text properties around converted CRs, the undo
;; list, and the untouched unix case.  Values were taken from the
;; pre-change binary; the modification tick is intentionally NOT
;; pinned (an engine splice bumps it once per converted CR, exactly
;; like the DOS branch's deletions already did).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s|%S|%S\n" name expected actual))))

(defvar eolp--mac (coding-system-change-eol-conversion 'utf-8 'mac))
(defvar eolp--dos (coding-system-change-eol-conversion 'utf-8 'dos))

;; 1. mac conversion in a buffer, and mirror consistency.
(with-temp-buffer
  (insert "a\rb\rc")
  (decode-coding-region (point-min) (point-max) eolp--mac)
  (egr--check "eolpin-mac-bytes" '(97 10 98 10 99)
              (string-to-list (buffer-string)))
  (let ((snap (buffer-snapshot)))
    (egr--check "eolpin-mac-mirror" t
                (equal (buffer-snapshot-text snap) (buffer-string)))))

;; 2. string destination path.
(egr--check "eolpin-mac-string" '(97 10 98)
            (string-to-list (decode-coding-string "a\rb" eolp--mac)))

;; 3. Properties around the converted CR are not inherited.
(with-temp-buffer
  (insert "a\rb")
  (put-text-property 1 4 'face 'bold)
  (decode-coding-region (point-min) (point-max) eolp--mac)
  (egr--check "eolpin-mac-props" '(nil nil)
              (list (get-text-property 2 'face)
                    (get-text-property 3 'face))))

;; 4. Undo list unchanged by the conversion.
(with-temp-buffer
  (insert "a\rb")
  (setq buffer-undo-list nil)
  (decode-coding-region (point-min) (point-max) eolp--mac)
  (egr--check "eolpin-mac-undo" '((1 . 4) ("a\rb" . 1))
              buffer-undo-list))

;; 5. DOS CRLF conversion (untouched branch) and mirror consistency.
(with-temp-buffer
  (insert "a\r\nb\r\nc")
  (decode-coding-region (point-min) (point-max) eolp--dos)
  (egr--check "eolpin-dos-bytes" '(97 10 98 10 99)
              (string-to-list (buffer-string)))
  (let ((snap (buffer-snapshot)))
    (egr--check "eolpin-dos-mirror" t
                (equal (buffer-snapshot-text snap) (buffer-string)))))

;; 6. Unix EOL: no conversion at all.
(with-temp-buffer
  (insert "a\rb")
  (decode-coding-region (point-min) (point-max)
                        (coding-system-change-eol-conversion 'utf-8 'unix))
  (egr--check "eolpin-unix-bytes" '(97 13 98)
              (string-to-list (buffer-string))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
