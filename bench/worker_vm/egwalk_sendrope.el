;;; egwalk_sendrope.el --- process-send-region via rope copy -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 332 (M1 wiring).
;; Fprocess_send_region copies the span out of the
;; rope mirror into malloc storage
;; (buffer_rope_copy_bytes) before send_process.
;; Bench: multibyte text echoed through `cat' equals
;; the sent text (EOF + await exit flushes cat), a
;; 5000-char region, empty region.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun sdr--echo (_text)
  "Send current buffer content to cat, return echoed string."
  (let* ((outbuf (get-buffer-create "sdr-out"))
         (wantlen (length (buffer-string)))
         (proc (make-process :name "sdr-cat" :buffer outbuf
                             :noquery t :command '("cat" "-u")
                             :sentinel (lambda (_proc _event) nil))))
    (set-process-coding-system proc 'utf-8 'utf-8)
    (process-send-region proc (point-min) (point-max))
    (process-send-eof proc)
    ;; Exit alone is not enough: the final chunk may still be
    ;; in flight, so wait for exit AND the full echo.
    (let ((deadline (+ (float-time) 30)))
      (while (and (< (float-time) deadline)
                  (not (and (eq (process-status proc) 'exit)
                            (>= (with-current-buffer outbuf
                                  (length (buffer-string)))
                                wantlen))))
        (accept-process-output proc 0.1)))
    (prog1 (with-current-buffer outbuf (buffer-string))
      (delete-process proc)
      (kill-buffer outbuf))))

(with-temp-buffer
  (insert "a" #xE9 "\n" #x20AC "b\nend")
  (egr--check "sendrope-basic" (buffer-string) (sdr--echo (buffer-string))))

(with-temp-buffer
  (let ((i 0))
    (while (< i 1000)
      (insert (string ?a #xE9 ?b #x20AC ?\n))
      (setq i (1+ i))))
  (egr--check "sendrope-large" (buffer-string) (sdr--echo (buffer-string))))

(with-temp-buffer
  (egr--check "sendrope-empty" "" (sdr--echo "")))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
