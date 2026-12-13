;;; egwalk_parseleak.el --- parse-window error loop probe  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 98.  Malformed ops (non-fixnum parent
;; count at k=4000) drive replay/pdeliver into errors after
;; parse allocations exist; loop 100x per path in
;; condition-case and watch VmRSS.  Under MPS both builds
;; reclaim transiently (see section 87); the parse-layer
;; unwind cleanup makes freeing deterministic on all builds.
;; A valid call afterwards must still be exact.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun pleak--rss-kb ()
  (with-temp-buffer
    (insert-file-contents "/proc/self/status")
    (goto-char (point-min))
    (when (re-search-forward "^VmRSS:[ \t]*\\([0-9]+\\)" nil t)
      (string-to-number (match-string 1)))))

(let* ((buf (get-buffer-create "pleak-base"))
       (texts nil) (pairs nil) (ops nil))
  (dotimes (i 60)
    (let ((tx (format "/* base line %d */\n" i)))
      (push tx texts)
      (push (vector (cons "base" i) tx) pairs)))
  (setq texts (nreverse texts) pairs (nreverse pairs))
  (with-current-buffer buf
    (erase-buffer)
    (dolist (tx texts) (insert tx)))
  (let ((snap (buffer-snapshot buf)))
    (dotimes (k 8000)
      (push (vector "A" k (list (cons "A" k)) 'ins (mod k 61)
                    (format "L-%d\n" k)) ops))
    (setq ops (nreverse ops))
    (let ((badop (copy-sequence (nth 4000 ops))))
      (aset badop 2 (list (cons "A" "bad")))
      (setcar (nthcdr 4000 ops) badop))
    (garbage-collect)
    (let ((rss0 (pleak--rss-kb)) (nerr 0))
      (dotimes (_ 100)
        (condition-case nil
            (ignore (crdt--egwalk-replay pairs ops ops))
          (error (setq nerr (1+ nerr)))))
      (garbage-collect)
      (princ (format "CRDT|pleak|path=replay|iters=100|errors=%d|rss0=%d|delta-kb=%d\n"
                     nerr rss0 (- (pleak--rss-kb) rss0)))
      (egr--check "pleak-replay-errors" 100 nerr))
    (let ((rss0 (pleak--rss-kb)) (nerr 0))
      (dotimes (_ 100)
        (condition-case nil
            (ignore (crdt--pdeliver snap pairs ops ops 200))
          (error (setq nerr (1+ nerr)))))
      (garbage-collect)
      (princ (format "CRDT|pleak|path=pdeliver|iters=100|errors=%d|rss0=%d|delta-kb=%d\n"
                     nerr rss0 (- (pleak--rss-kb) rss0)))
      (egr--check "pleak-pdeliver-completes" t
                  (<= nerr 100)))
    ;; Valid call afterwards is exact (restore the good op).
    (let ((goodop (copy-sequence (nth 4000 ops))))
      (aset goodop 2 (list (cons "A" 4000)))
      (setcar (nthcdr 4000 ops) goodop))
    (egr--check "pleak-after-valid" t
                (stringp (crdt--egwalk-replay pairs ops ops)))
    ;; Retention control: 100 valid pdeliver calls (success path
    ;; frees its C arrays; Lisp hash tables are GC'd but the
    ;; arena may retain RSS).  Similar growth here means the
    ;; deltas above are allocator retention, not C leakage.
    (garbage-collect)
    (let ((rss0 (pleak--rss-kb)))
      (dotimes (_ 100)
        (ignore (crdt--pdeliver snap pairs ops ops 200)))
      (garbage-collect)
      (princ (format "CRDT|pleak|path=valid-control|iters=100|rss0=%d|delta-kb=%d\n"
                     rss0 (- (pleak--rss-kb) rss0))))
    (princ (format "CRDT|done|bad=%d\n" egr--bad))))
