;;; egwalk_ewriterope.el --- e_write gap branch via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 355 (M1 wiring).
;; e_write (fileio.c) writes the no-encoding buffer
;; destination from a rope copy-out chunk instead of
;; BYTE_POS_ADDR over the gap (chunk capped at
;; E_WRITE_MAX bytes, char-boundary backed).
;; Bench: file bytes probed pre-change via
;; write-region + coding-system-for-write (no-
;; conversion ascii/unibyte/subset/gap-inside/empty,
;; utf-8 and iso-8859-1 encoding incl. dropped
;; unencodable char, append, 9MB chunked write,
;; 1.8MB utf-8 write, 8MiB char-boundary chunk).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--write-read (setup coding &optional region)
  "Write temp buffer per SETUP with CODING; return file bytes string."
  (let ((file (make-temp-name "/tmp/egr-ewrite-"))
        (coding-system-for-write coding))
    (with-temp-buffer
      (funcall setup)
      (if region
          (write-region (nth 0 region) (nth 1 region) file)
        (write-region (point-min) (point-max) file)))
    (prog1 (with-temp-buffer
             (set-buffer-multibyte nil)
             (insert-file-contents file)
             (buffer-string))
      (delete-file file))))

(egr--check "ewriterope-noconv" "hello world\n"
            (egr--write-read (lambda () (insert "hello world\n")) 'no-conversion))
(egr--check "ewriterope-utf8"
            (encode-coding-string (concat "caf" (string #xE9 #x20 #x20AC) "\n") 'utf-8)
            (egr--write-read (lambda () (insert "caf" #xE9 " " #x20AC "\n")) 'utf-8))
(egr--check "ewriterope-latin1"
            (encode-coding-string (concat "caf" (string #xE9) "\n") 'iso-8859-1)
            (egr--write-read (lambda () (insert "caf" #xE9 "\n")) 'iso-8859-1))
(egr--check "ewriterope-eurodrop" "x y"
            (egr--write-read (lambda () (insert "x" #x20AC "y")) 'iso-8859-1))
(egr--check "ewriterope-unibyte"
            (string-as-unibyte (concat "a" (string #xE9) "z"))
            (egr--write-read (lambda () (set-buffer-multibyte nil)
                               (insert (string-as-unibyte
                                        (concat "a" (string #xE9) "z"))))
                             'no-conversion))
(egr--check "ewriterope-subset" "2345"
            (egr--write-read (lambda () (insert "0123456789")) 'no-conversion '(3 7)))
(egr--check "ewriterope-empty" ""
            (egr--write-read (lambda () (insert "abc")) 'no-conversion '(2 2)))
(egr--check "ewriterope-gapinside" "0123456789ABCDEF"
            (egr--write-read (lambda () (insert "0123456789ABCDEF") (goto-char 9))
                             'no-conversion))

(let ((file (make-temp-name "/tmp/egr-ewrite-app-"))
      (coding-system-for-write 'no-conversion))
  (with-temp-buffer (insert "ab") (write-region (point-min) (point-max) file))
  (with-temp-buffer (insert "cd") (write-region (point-min) (point-max) file t))
  (egr--check "ewriterope-append" "abcd"
              (with-temp-buffer
                (set-buffer-multibyte nil)
                (insert-file-contents file)
                (buffer-string)))
  (delete-file file))

(let ((bytes (egr--write-read
              (lambda () (insert (apply #'concat (make-list 900000 "abcdefghij"))))
              'no-conversion)))
  (egr--check "ewriterope-large-len" 9000000 (length bytes))
  (egr--check "ewriterope-large-hash"
              "5ae2b61915b0b7c1d907849e52f243f0c7263d60adf3ce2f042908cabe8ac8c9"
              (secure-hash 'sha256 bytes)))

(let ((bytes (egr--write-read
              (lambda () (insert (apply #'concat
                                        (make-list 200000 (concat "caf" (string #xE9 #x20AC) "x")))))
              'utf-8)))
  (egr--check "ewriterope-largeutf8-len" 1800000 (length bytes))
  (egr--check "ewriterope-largeutf8-hash"
              "7f6cecfeb80c18b0485db68f2f7b0331da0c3acfe6cd0c40b37991480d9cd852"
              (secure-hash 'sha256 bytes)))

(let ((bytes (egr--write-read
              (lambda () (insert (make-string 8388607 ?a) #xE9 "end"))
              'no-conversion)))
  (egr--check "ewriterope-boundary-len" 8388612 (length bytes))
  (egr--check "ewriterope-boundary-hash"
              "dce96a1f340cfde00bd8b08c2115371717a33a377f86c7b5709e8ce9df18732e"
              (secure-hash 'sha256 bytes)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
