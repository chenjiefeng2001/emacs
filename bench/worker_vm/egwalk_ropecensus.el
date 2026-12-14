;;; egwalk_ropecensus.el --- rope rebuild trigger census -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 210.  Extends section 124's
;; hook-bypass audit to a mixed-operation census: per
;; operation on a fresh buffer (baseline snapshot built
;; first), the delta of `buffer-snapshot-rope-rebuilds'
;; over the operation plus a following snapshot must be
;; 0 -- i.e. every path stays incremental -- and the
;; snapshot text must equal the (widened) buffer text.
;; Ops: insert, delete, replace-match, erase+insert,
;; undo, text properties (set/add), inhibit-hooks
;; insert (section 124 path), multibyte insert,
;; replace-buffer-contents (chunked, section 125),
;; narrow-only snapshot, narrow+insert+widen.

(require 'cl-lib)

(defvar rc--bad 0)

(defun rc--check (name expected actual)
  (unless (equal expected actual)
    (setq rc--bad (1+ rc--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar rc--base
  (apply #'concat
         (let ((l nil))
           (dotimes (i 200)
             (push (format "line %d lorem ipsum dolor sit amet\n" i) l))
           (nreverse l))))

(defun rc--fresh (name)
  (let ((buf (get-buffer-create name)))
    (with-current-buffer buf
      (erase-buffer)
      (insert rc--base)
      (set-buffer-modified-p nil))
    (buffer-snapshot buf)
    buf))

(defun rc--delta (buf fn)
  (let ((c0 (buffer-snapshot-rope-rebuilds)))
    (with-current-buffer buf (funcall fn))
    (buffer-snapshot buf)
    (- (buffer-snapshot-rope-rebuilds) c0)))

(defun rc--run-op (name fn)
  (let* ((buf (rc--fresh (format "ropecensus-%s" name)))
         (d (rc--delta buf fn))
         (full (with-current-buffer buf
                 (save-restriction (widen) (buffer-string))))
         (snaptext (buffer-snapshot-text (buffer-snapshot buf))))
    (rc--check (format "ropecensus-%s-delta" name) 0 d)
    (rc--check (format "ropecensus-%s-text" name) full snaptext)
    (princ (format "CRDT|ropecensus|op=%s|delta=%d|bad=%d\n"
                   name d rc--bad))
    (kill-buffer buf)))

(rc--run-op "insert"
            (lambda ()
              (goto-char (point-max))
              (insert "tail\n")))
(rc--run-op "delete"
            (lambda () (delete-region 100 200)))
(rc--run-op "replace-match"
            (lambda ()
              (goto-char (point-min))
              (re-search-forward "line 42")
              (replace-match "LINE-X")))
(rc--run-op "erase-insert"
            (lambda ()
              (erase-buffer)
              (insert "brand new\n")))
(rc--run-op "undo"
            (lambda ()
              (undo-boundary)
              (goto-char (point-max))
              (insert "UNDO-ME\n")
              (undo-boundary)
              (undo)))
(rc--run-op "props-set"
            (lambda () (set-text-properties 100 200 '(face bold))))
(rc--run-op "props-add"
            (lambda () (add-text-properties 100 200 '(invisible t))))
(rc--run-op "inhibit"
            (lambda ()
              (let ((inhibit-modification-hooks t))
                (goto-char (point-max))
                (insert "inhibited\n"))))
(rc--run-op "multibyte"
            (lambda ()
              (goto-char (point-max))
              (insert "héllo wörld ☃\n")))
(rc--run-op "rbc"
            (lambda ()
              (let ((src (get-buffer-create "ropecensus-rbc-src")))
                (with-current-buffer src
                  (erase-buffer)
                  (insert (replace-regexp-in-string
                           "lorem" "LOREM" rc--base)))
                (replace-buffer-contents src)
                (kill-buffer src))))
(rc--run-op "narrow-only"
            (lambda () (narrow-to-region 1000 3000)))
(rc--run-op "narrow-insert"
            (lambda ()
              (narrow-to-region 1000 3000)
              (goto-char 2000)
              (insert "X")
              (widen)))

(princ (format "CRDT|done|bad=%d\n" rc--bad))
