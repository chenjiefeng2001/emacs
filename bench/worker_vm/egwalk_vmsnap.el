;;; egwalk_vmsnap.el --- cross-VM snapshot/rope sync -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 154.  The incremental rope lives
;; in the shared buffer_text, maintained by whichever VM
;; edits.  An isolated worker taking snapshots of the
;; main buffer must see current text through the fast
;; path (no rebuilds) after main-VM hooked edits, and
;; snapshot cost from the worker should match main.
;; Phases: A main snapshot loop; B worker snapshot loop
;; (no edits); C interleaved main-edit -> worker-snapshot
;; x50 with text verification and rebuild-counter delta.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "2000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let* ((buf (get-buffer-create "vmsnap-main"))
       (parts nil))
  (dotimes (i egr--lines)
    (push (if (zerop (mod i 10))
              (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
            (format "/* filler line %d */\n" i))
          parts))
  (setq parts (nreverse parts))
  (with-current-buffer buf
    (erase-buffer)
    (dolist (tx parts) (insert tx))
    (setq buffer-undo-list nil))
  (buffer-snapshot buf)
  ;; Phase A: main-VM snapshot loop.
  (let ((t0 (float-time)) (last nil))
    (dotimes (_ 1000) (setq last (buffer-snapshot buf)))
    (egr--check "vmsnap-a-text" t
                (equal (buffer-snapshot-text last)
                       (with-current-buffer buf (buffer-string))))
    (princ (format "CRDT|vmsnap-main|iters=1000|us-per=%.2f|bad=%d\n"
                   (* 1000.0 (- (float-time) t0)) egr--bad)))
  ;; Phase B: isolated worker snapshot loop (no edits).
  (let* ((result nil)
         (th (make-thread
              (lambda ()
                (let ((t0 (float-time)) (last nil) (ok t))
                  (dotimes (_ 1000)
                    (setq last (buffer-snapshot buf))
                    (unless (= (buffer-snapshot-chars last)
                                (buffer-size buf))
                      (setq ok nil)))
                  (setq result
                        (list (* 1000.0 (- (float-time) t0)) ok
                              (buffer-snapshot-text last)))))
              nil nil t)))
    (thread-join th)
    (egr--check "vmsnap-b-ok" t (nth 1 result))
    (egr--check "vmsnap-b-text" t
                (equal (nth 2 result)
                       (with-current-buffer buf (buffer-string))))
    (princ (format "CRDT|vmsnap-worker|iters=1000|us-per=%.2f|bad=%d\n"
                   (car result) egr--bad)))
  ;; Phase C: interleaved main edits -> worker snapshots.
  (let* ((ch-in (make-channel))
         (ch-out (make-channel))
         (worker
          (make-thread
           (lambda ()
             (let ((done nil))
               (while (not done)
                 (let ((msg (channel-receive ch-in)))
                   (if (eq msg 'stop)
                       (setq done t)
                     (channel-send
                      ch-out
                      (buffer-snapshot-text (buffer-snapshot buf))))))))
           nil nil t))
         (r0 (buffer-snapshot-rope-rebuilds))
         (ok t)
         (t0 (float-time)))
    (dotimes (k 50)
      (with-current-buffer buf
        (goto-char (point-min))
        (insert (format "X%d" k)))
      (channel-send ch-in 'snap)
      (let ((res (channel-receive ch-out)))
        (unless (equal res (with-current-buffer buf (buffer-string)))
          (setq ok nil)
          (princ (format "CRDT|FAIL|vmsnap-c-%d\n" k)))))
    (egr--check "vmsnap-c-ok" t ok)
    (princ (format "CRDT|vmsnap-interleave|iters=50|sec=%.3f|rebuilds=%d|bad=%d\n"
                   (- (float-time) t0)
                   (- (buffer-snapshot-rope-rebuilds) r0) egr--bad))
    (channel-send ch-in 'stop)
    (thread-join worker))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
