;;; egwalk_leak.el --- error-path allocation leak probe  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 87.  Repeatedly inject quit into
;; `crdt--pdeliver' and `crdt--egwalk-replay' (flag set before
;; the call; first maybe_quit poll inside throws after all
;; parse/ctx arrays are allocated) and watch VmRSS.  A flat
;; RSS after the fix vs growth before it is the criterion.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun leak--rss-kb ()
  (with-temp-buffer
    (insert-file-contents "/proc/self/status")
    (goto-char (point-min))
    (when (re-search-forward "^VmRSS:[ \t]*\\([0-9]+\\)" nil t)
      (string-to-number (match-string 1)))))

(let* ((buf (get-buffer-create "leak-base"))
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
                    (format "L-%d\n" k))
            ops))
    (setq ops (nreverse ops))
    ;; Warmup (full successful calls), then measure.
    (ignore (crdt--pdeliver snap pairs ops ops 200))
    (ignore (crdt--egwalk-replay pairs ops ops))
    (garbage-collect)
    (let ((rss0 (leak--rss-kb)))
      (dotimes (_ 100)
        (condition-case nil
            (progn (crdt--test-set-quit)
                   (ignore (crdt--pdeliver snap pairs ops ops 200)))
          (quit nil)))
      (garbage-collect)
      (let ((rss1 (leak--rss-kb)))
        (princ (format "CRDT|leak|path=pdeliver|iters=100|rss0=%d|rss1=%d|delta-kb=%d\n"
                       rss0 rss1 (- rss1 rss0)))))
    (garbage-collect)
    (let ((rss0 (leak--rss-kb)))
      (dotimes (_ 100)
        (condition-case nil
            (progn (crdt--test-set-quit)
                   (ignore (crdt--egwalk-replay pairs ops ops)))
          (quit nil)))
      (garbage-collect)
      (let ((rss1 (leak--rss-kb)))
        (princ (format "CRDT|leak|path=replay|iters=100|rss0=%d|rss1=%d|delta-kb=%d\n"
                       rss0 rss1 (- rss1 rss0)))))
    (princ (format "CRDT|done|bad=%d\n" egr--bad))))
