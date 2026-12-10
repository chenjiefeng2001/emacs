;; -*- lexical-binding: t; -*-
;; Genuine cross-process check for the wire carriers (WORKER_VM.md
;; sections 19 and 20).  Run twice, in two separate Emacs processes:
;;
;;   WPC_MODE=produce WPC_DIR=/tmp/wpc ... -l wire_proc_check.el
;;   WPC_MODE=consume WPC_DIR=/tmp/wpc ... -l wire_proc_check.el
;;
;; The producer writes the snapshot text, the printable wire, the binary
;; wire, and the expected parser signature.  The consumer reads only
;; those files: no Lisp object is shared, so this is the process
;; boundary the in-process channel avoids.
(require 'syntax)

(defun wpc-build ()
  (dotimes (i 500)
    (insert (format "(setq a%d '#s(hash-table data (k %d)))\n" i i))
    (insert (format "(setq b%d #&%d\"\\377\")\n" i (1+ (% i 8))))
    (insert (format "(setq c%d #^^[1 2 %d])\n" i i))
    (insert (format "(setq d%d (list ?\\N{LATIN SMALL LETTER A} %d))\n" i i))
    (insert (format "(setq e%d '(|x| ,@(list %d)))\n" i i))
    (insert (format "(defun g%d (x) \"multi\nline %d\" (+ x %d))\n" i i i))))

(defun wpc-sig ()
  (let (out)
    (let ((pos (point-min)))
      (while (<= pos (point-max))
        (let ((p (syntax-ppss pos)))
          (push (list pos (nth 0 p) (nth 3 p) (nth 4 p) (nth 8 p)) out))
        (setq pos (+ pos 13))))
    (nreverse out)))

(defun wpc-path (name)
  (expand-file-name name (getenv "WPC_DIR")))

(defun wpc-write-binary (string file)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert string)
    (let ((coding-system-for-write 'binary))
      (write-region (point-min) (point-max) file nil 'silent))))

(defun wpc-read-binary (file)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(let ((mode (getenv "WPC_MODE")))
  (cond
   ((equal mode "produce")
    (with-temp-buffer
      (emacs-lisp-mode)
      (wpc-build)
      (car (syntax-ppss (point-max)))
      (let* ((snapshot (buffer-snapshot))
             (text (buffer-substring-no-properties (point-min) (point-max)))
             (expected (wpc-sig))
             (t0 (float-time))
             (wire (buffer-snapshot-syntax-properties-wire snapshot))
             (wire-ms (* 1000 (- (float-time) t0)))
             (t1 (float-time))
             (binary (buffer-snapshot-syntax-properties-binary snapshot))
             (binary-ms (* 1000 (- (float-time) t1)))
             (wire-string (plist-get wire :wire))
             (binary-string (plist-get binary :binary)))
        (with-temp-file (wpc-path "text.txt")
          (set-buffer-file-coding-system 'utf-8-unix)
          (insert text))
        (with-temp-file (wpc-path "wire.txt")
          (set-buffer-file-coding-system 'utf-8-unix)
          (insert wire-string))
        (wpc-write-binary binary-string (wpc-path "binary.bin"))
        (with-temp-file (wpc-path "expected.el")
          (set-buffer-file-coding-system 'utf-8-unix)
          (let ((print-length nil) (print-level nil))
            (prin1 expected (current-buffer))))
        (princ (format "PRODUCE chars=%d wire_bytes=%d binary_bytes=%d wire_encode_ms=%.3f binary_encode_ms=%.3f\n"
                       (length text)
                       (string-bytes wire-string)
                       (string-bytes binary-string)
                       wire-ms binary-ms))
        (kill-emacs 0))))
   ((equal mode "consume")
    (with-temp-buffer
      (insert-file-contents (wpc-path "text.txt"))
      (let ((text (buffer-string)))
        (with-temp-buffer
          (insert-file-contents (wpc-path "wire.txt"))
          (let ((wire (buffer-string))
                (binary (wpc-read-binary (wpc-path "binary.bin"))))
            (with-temp-buffer
              (insert-file-contents (wpc-path "expected.el"))
              (let* ((expected (car (read-from-string (buffer-string))))
                     (t0 (float-time))
                     (wire-table (buffer-snapshot--decode-syntax-wire wire))
                     (wire-ms (* 1000 (- (float-time) t0)))
                     (t1 (float-time))
                     (binary-table (buffer-snapshot--decode-syntax-binary binary))
                     (binary-ms (* 1000 (- (float-time) t1)))
                     (t2 (float-time)))
                (with-temp-buffer
                  (emacs-lisp-mode)
                  (insert text)
                  (buffer-snapshot-apply-syntax-properties
                   (list :complete t :table binary-table))
                  (let ((apply-ms (* 1000 (- (float-time) t2)))
                        (got (wpc-sig)))
                    (princ (format
                            "CONSUME segs=%d binary_segs=%d wire_decode_ms=%.3f binary_decode_ms=%.3f apply_ms=%.3f binary_match=%s wire_match=%s\n"
                            (/ (length wire-table) 3)
                            (/ (length binary-table) 3)
                            wire-ms binary-ms apply-ms
                            (if (equal got expected) "yes" "no")
                            (if (equal wire-table binary-table) "yes" "no")))
                    (kill-emacs (if (and (equal got expected)
                                         (equal wire-table binary-table))
                                    0 1)))))))))))
   (t (error "Set WPC_MODE to produce or consume"))))
