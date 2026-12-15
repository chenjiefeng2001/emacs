;;; egwalk_pubcost.el --- publish-edits locality cost -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 266.  Re-measures the section
;; 52-era observation ("commit path not yet O(changed
;; leaves): spread edits collapse to one file-spanning
;; hunk") on the current publish path: 8 buffers x
;; 2000 lines, three paired modes timed in one session:
;;   A localized: one hunk, first publish per buffer;
;;   B spread:    all ~200 hunks, first publish;
;;   C chained:   one hunk against B's recorded root
;;                (expected-root CAS, section 97).
;; Final snapshot texts asserted exact in every mode.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "2000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun pc--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun pc--first-hunk (text from to)
  (when (string-match (regexp-quote from) text)
    (list (vector (match-beginning 0) (match-end 0) to))))

(defun pc--replace-first (text from to)
  (string-match (regexp-quote from) text)
  (concat (substring text 0 (match-beginning 0)) to
          (substring text (match-end 0))))

(defun pc--texts ()
  (let ((parts nil))
    (dotimes (i egr--lines)
      (push (if (zerop (mod i 10))
                (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
              (format "/* filler line %d */\n" i))
            parts))
    (nreverse parts)))

(defun pc--fresh-buffers (tag texts)
  (let ((bufs (make-vector egr--files nil)))
    (dotimes (f egr--files)
      (let ((buf (get-buffer-create (format "pubcost-%s-%d" tag f))))
        (with-current-buffer buf
          (erase-buffer)
          (dolist (tx texts) (insert tx))
          (setq buffer-undo-list nil))
        (aset bufs f buf)))
    bufs))

(defun pc--kill-buffers (bufs)
  (dotimes (f egr--files) (kill-buffer (aref bufs f))))

(let* ((texts (pc--texts))
       (live (apply #'concat texts))
       (all-hunks (pc--rename-hunks live "old_func_name" "new_func_name"))
       (text-all (replace-regexp-in-string
                  "old_func_name" "new_func_name" live))
       (text-first (pc--replace-first live "old_func_name" "new_func_name"))
       (text-chain (pc--replace-first text-all "new_func_name"
                                      "final_func_name")))
  ;; A: localized first publish.
  (let ((bufs (pc--fresh-buffers "a" texts))
        (t0 (float-time)))
    (dotimes (f egr--files)
      (buffer-publish-edits (aref bufs f)
                            (pc--first-hunk live "old_func_name"
                                            "new_func_name")
                            'pc-a))
    (princ (format "CRDT|pubcost-a|files=%d|hunks=1|ms=%.3f|bad=%d\n"
                   egr--files (* 1000.0 (- (float-time) t0)) egr--bad))
    (dotimes (f egr--files)
      (egr--check (format "pubcost-a-text-%d" f) text-first
                  (buffer-snapshot-text
                   (buffer-published-snapshot (aref bufs f)))))
    (pc--kill-buffers bufs))
  ;; B: spread first publish.
  (let ((bufs (pc--fresh-buffers "b" texts))
        (t0 (float-time)))
    (dotimes (f egr--files)
      (buffer-publish-edits (aref bufs f) all-hunks 'pc-b))
    (princ (format "CRDT|pubcost-b|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                   egr--files (length all-hunks)
                   (* 1000.0 (- (float-time) t0)) egr--bad))
    (dotimes (f egr--files)
      (egr--check (format "pubcost-b-text-%d" f) text-all
                  (buffer-snapshot-text
                   (buffer-published-snapshot (aref bufs f)))))
    ;; C: chained localized publish against B's roots.
    (let ((t1 (float-time)))
      (dotimes (f egr--files)
        (let ((buf (aref bufs f)))
          (buffer-publish-edits
           buf (pc--first-hunk text-all "new_func_name" "final_func_name")
           'pc-c (buffer-published-snapshot buf))))
      (princ (format "CRDT|pubcost-c|files=%d|hunks=1|ms=%.3f|bad=%d\n"
                     egr--files (* 1000.0 (- (float-time) t1)) egr--bad))
      (dotimes (f egr--files)
        (egr--check (format "pubcost-c-text-%d" f) text-chain
                    (buffer-snapshot-text
                     (buffer-published-snapshot (aref bufs f))))))
    (pc--kill-buffers bufs)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
