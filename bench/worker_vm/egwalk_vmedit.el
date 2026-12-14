;;; egwalk_vmedit.el --- cross-VM edit visibility -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 155.  Reverse direction of
;; section 154: an isolated worker edits the main
;; buffer's live text (hooked insert/delete via
;; with-current-buffer), and the main VM snapshots
;; after each edit through the incremental rope.
;; 50 rounds: worker inserts a marker at point-min
;; (even rounds) or deletes one char at point-min
;; (odd rounds); main verifies snapshot text equals
;; buffer-string and records the rebuild delta.
;; Channel ping-pong serializes the two VMs.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let* ((buf (get-buffer-create "vmedit-main"))
       (ch-in (make-channel))
       (ch-out (make-channel)))
  (with-current-buffer buf
    (erase-buffer)
    (insert (apply #'concat
                   (make-list 500 "/* filler line for vmedit */\n"))))
  (buffer-snapshot buf)
  (let ((worker
         (make-thread
          (lambda ()
            (let ((done nil))
              (while (not done)
                (let ((msg (channel-receive ch-in)))
                  (cond
                   ((eq msg 'stop) (setq done t))
                   ((eq (car msg) 'insert)
                    (with-current-buffer buf
                      (goto-char (point-min))
                      (insert (cadr msg)))
                    (channel-send ch-out 'done))
                   ((eq (car msg) 'delete)
                    (with-current-buffer buf
                      (goto-char (point-min))
                      (delete-char 1))
                    (channel-send ch-out 'done)))))))
          nil nil t))
        (r0 (buffer-snapshot-rope-rebuilds))
        (ok t)
        (t0 (float-time)))
    (dotimes (k 50)
      (channel-send ch-in (if (evenp k)
                              (list 'insert (format "W%d;" k))
                            '(delete)))
      (unless (eq (channel-receive ch-out) 'done)
        (setq ok nil)
        (princ (format "CRDT|FAIL|vmedit-ack-%d\n" k)))
      (let ((snap (buffer-snapshot buf)))
        (unless (equal (buffer-snapshot-text snap)
                       (with-current-buffer buf (buffer-string)))
          (setq ok nil)
          (princ (format "CRDT|FAIL|vmedit-text-%d\n" k)))))
    (egr--check "vmedit-ok" t ok)
    (princ (format "CRDT|vmedit|iters=50|sec=%.3f|rebuilds=%d|bad=%d\n"
                   (- (float-time) t0)
                   (- (buffer-snapshot-rope-rebuilds) r0) egr--bad))
    (channel-send ch-in 'stop)
    (thread-join worker))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
