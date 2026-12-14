;;; egwalk_ropebypass.el --- rope rebuild trigger audit -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 124.  Following section 123: the
;; incremental rope is maintained from signal_before/after_
;; change (insdel.c), and buffer_rope_drop has exactly five
;; call sites, all inside buffer_rope_after_change.  This
;; bench probes the candidate bypass paths empirically --
;; inhibited modification hooks, text-property-only changes,
;; erase+refill, undo, combine-after-change replay, a
;; multibyte representation flip, and a forced leaf-limit
;; drop -- recording the rebuild-counter delta of the next
;; snapshot in each case (0 = incremental path held).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun r124--fresh (name text)
  (let ((buf (get-buffer-create name)))
    (with-current-buffer buf
      (erase-buffer)
      (setq buffer-undo-list nil)
      (insert text))
    buf))

(defun r124--delta (buf thunk)
  "Run THUNK in BUF, snapshot, return (REBUILD-DELTA TEXT-OK)."
  (let ((r0 (buffer-snapshot-rope-rebuilds)))
    (with-current-buffer buf (funcall thunk))
    (let ((snap (buffer-snapshot buf)))
      (list (- (buffer-snapshot-rope-rebuilds) r0)
            (equal (buffer-snapshot-text snap)
                   (with-current-buffer buf (buffer-string)))))))

(defconst r124--text
  (apply #'concat (make-list 500 "/* filler line */\n")))

;; Establish the rope on a fresh buffer.
(defun r124--establish (buf)
  (buffer-snapshot buf))

;; A: inhibited modification hooks.
(let ((buf (r124--fresh "r124-a" r124--text)))
  (r124--establish buf)
  (pcase-let ((`(,d ,ok) (r124--delta buf (lambda ()
                                          (let ((inhibit-modification-hooks t))
                                            (dotimes (_ 100) (insert "x")))))))
    (egr--check "bypass-inhibit-rebuilds" 0 d)
    (egr--check "bypass-inhibit-text" t ok)
    (princ (format "CRDT|bypass-inhibit|rebuilds=%d|bad=%d\n" d egr--bad)))
  (kill-buffer buf))

;; B: text-property-only change.
(let ((buf (r124--fresh "r124-b" r124--text)))
  (r124--establish buf)
  (pcase-let ((`(,d ,ok) (r124--delta buf (lambda ()
                                          (put-text-property 10 100 'face 'bold)))))
    (egr--check "bypass-props-rebuilds" 0 d)
    (egr--check "bypass-props-text" t ok)
    (princ (format "CRDT|bypass-props|rebuilds=%d|bad=%d\n" d egr--bad)))
  (kill-buffer buf))

;; C: erase + refill.
(let ((buf (r124--fresh "r124-c" r124--text)))
  (r124--establish buf)
  (pcase-let ((`(,d ,ok) (r124--delta buf (lambda ()
                                          (erase-buffer)
                                          (insert r124--text)))))
    (egr--check "bypass-erase-rebuilds" 0 d)
    (egr--check "bypass-erase-text" t ok)
    (princ (format "CRDT|bypass-erase|rebuilds=%d|bad=%d\n" d egr--bad)))
  (kill-buffer buf))

;; D: undo of an insert.
(let ((buf (get-buffer-create "r124-d")))
  (with-current-buffer buf
    (erase-buffer)
    (insert r124--text)
    (undo-boundary)
    (insert "UNDO-ME")
    (undo-boundary))
  (r124--establish buf)
  (pcase-let ((`(,d ,ok) (r124--delta buf (lambda () (undo)))))
    (egr--check "bypass-undo-rebuilds" 0 d)
    (egr--check "bypass-undo-text" t ok)
    (princ (format "CRDT|bypass-undo|rebuilds=%d|bad=%d\n" d egr--bad)))
  (kill-buffer buf))

;; E: combine-after-change-calls replay.
(let ((buf (r124--fresh "r124-e" r124--text)))
  (r124--establish buf)
  (pcase-let ((`(,d ,ok) (r124--delta buf (lambda ()
                                          (let ((combine-after-change-calls t))
                                            (dotimes (_ 50) (insert "z")))))))
    (egr--check "bypass-combine-rebuilds" 0 d)
    (egr--check "bypass-combine-text" t ok)
    (princ (format "CRDT|bypass-combine|rebuilds=%d|bad=%d\n" d egr--bad)))
  (kill-buffer buf))

;; F: multibyte representation flip (observe delta, check text).
(let ((buf (r124--fresh "r124-f" r124--text)))
  (with-current-buffer buf (set-buffer-multibyte nil))
  (r124--establish buf)
  (pcase-let ((`(,d ,ok) (r124--delta buf (lambda () (insert "é")))))
    (egr--check "bypass-multibyte-text" t ok)
    (princ (format "CRDT|bypass-multibyte|rebuilds=%d|bad=%d\n" d egr--bad)))
  (kill-buffer buf))

;; G: forced leaf-limit drop.  Limit 10 < the ~10 leaves of a
;; 10 KB buffer... use the 500-line text (~10 KB, 10 leaves);
;; limit 4 forces a drop at the 1024-edit periodic check.
(let ((buf (r124--fresh "r124-g" r124--text))
      (old-limit buffer-snapshot-rope--leaf-limit))
  (r124--establish buf)
  (setq buffer-snapshot-rope--leaf-limit 4)
  (unwind-protect
      (pcase-let ((`(,d ,ok) (r124--delta buf (lambda ()
                                              (dotimes (_ 1100)
                                                (goto-char 50)
                                                (insert "q"))))))
        (egr--check "bypass-leaflimit-rebuilds" 1 d)
        (egr--check "bypass-leaflimit-text" t ok)
        (princ (format "CRDT|bypass-leaflimit|rebuilds=%d|bad=%d\n" d egr--bad)))
    (setq buffer-snapshot-rope--leaf-limit old-limit))
  (kill-buffer buf))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
