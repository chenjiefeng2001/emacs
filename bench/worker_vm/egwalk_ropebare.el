;;; egwalk_ropebare.el --- bare insert-path rope audit -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 125.  Completes section 124's audit:
;; Lisp-visible bulk/bare modification paths that insert
;; without an obvious prepare+signal pair -- insert-file-
;; contents, replace-buffer-contents (one prepare, many
;; internal changes, one final signal), process output
;; (process.c prepares + signals), and *Messages* (C-level
;; message insertion).  Each: establish the rope, apply the
;; path, snapshot, record the rebuild-counter delta.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun r125--fresh (name text)
  (let ((buf (get-buffer-create name)))
    (with-current-buffer buf
      (erase-buffer)
      (setq buffer-undo-list nil)
      (insert text))
    buf))

(defun r125--delta (buf thunk)
  (let ((r0 (buffer-snapshot-rope-rebuilds)))
    (funcall thunk)
    (let ((snap (buffer-snapshot buf)))
      (list (- (buffer-snapshot-rope-rebuilds) r0)
            (equal (buffer-snapshot-text snap)
                   (with-current-buffer buf (buffer-string)))))))

(defconst r125--text
  (apply #'concat (make-list 500 "/* filler line */\n")))

;; A: insert-file-contents at end.
(let* ((buf (r125--fresh "r125-a" r125--text))
       (file (make-temp-file "r125")))
  (with-temp-file file (insert "FILE-TAIL\n"))
  (buffer-snapshot buf)
  (pcase-let ((`(,d ,ok) (r125--delta buf (lambda ()
                                          (with-current-buffer buf
                                            (goto-char (point-max))
                                            (insert-file-contents file))))))
    (egr--check "bare-ifc-rebuilds" 0 d)
    (egr--check "bare-ifc-text" t ok)
    (princ (format "CRDT|bare-ifc|rebuilds=%d|bad=%d\n" d egr--bad)))
  (delete-file file)
  (kill-buffer buf))

;; B: replace-buffer-contents with a lightly edited copy.
(let ((buf (r125--fresh "r125-b" r125--text))
      (src (r125--fresh "r125-b-src" r125--text)))
  (with-current-buffer src
    (goto-char 100)
    (insert "EDITED "))
  (buffer-snapshot buf)
  (pcase-let ((`(,d ,ok) (r125--delta buf (lambda ()
                                          (with-current-buffer buf
                                            (replace-buffer-contents src))))))
    (egr--check "bare-rbc-rebuilds" 0 d)
    (egr--check "bare-rbc-text" t ok)
    (princ (format "CRDT|bare-rbc|rebuilds=%d|bad=%d\n" d egr--bad)))
  (kill-buffer buf)
  (kill-buffer src))

;; C: process output into its buffer.
(let ((buf (r125--fresh "r125-c" r125--text)))
  (buffer-snapshot buf)
  (let ((r0 (buffer-snapshot-rope-rebuilds)))
    (let ((proc (make-process :name "r125p" :buffer buf :noquery t
                              :command '("printf" "hello-proc\n"))))
      (while (process-live-p proc)
        (accept-process-output proc 0.1))
      (sleep-for 0.05))
    (let ((snap (buffer-snapshot buf)))
      (egr--check "bare-proc-text" t
                  (equal (buffer-snapshot-text snap)
                         (with-current-buffer buf (buffer-string))))
      (egr--check "bare-proc-rebuilds" 0
                  (- (buffer-snapshot-rope-rebuilds) r0))
      (princ (format "CRDT|bare-proc|rebuilds=%d|bad=%d\n"
                     (- (buffer-snapshot-rope-rebuilds) r0) egr--bad))))
  (kill-buffer buf))

;; D: *Messages* via (message ...) -- C-level insertion.
(let ((mbuf (get-buffer "*Messages*")))
  (when mbuf
    (buffer-snapshot mbuf)
    (let ((r0 (buffer-snapshot-rope-rebuilds)))
      (message "r125probe")
      (let ((snap (buffer-snapshot mbuf)))
        (egr--check "bare-messages-text" t
                    (equal (buffer-snapshot-text snap)
                           (with-current-buffer mbuf (buffer-string))))
        ;; No modification signals fire for *Messages* insertion
        ;; (hooks 0/0 in the section 125 probe): rebuild is the
        ;; documented remaining trigger here.
        (egr--check "bare-messages-rebuilds" 1
                    (- (buffer-snapshot-rope-rebuilds) r0))
        (princ (format "CRDT|bare-messages|rebuilds=%d|bad=%d\n"
                       (- (buffer-snapshot-rope-rebuilds) r0) egr--bad))))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
