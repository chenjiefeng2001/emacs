;;; egwalk_workspace.el --- multi-buffer workspace transactions  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 82.  Per-buffer writer-ownership
;; handoff protocol and speculative workspace transactions
;; over the section 44/45 fork/replace primitives: N files,
;; worker branches forked O(1) from published roots, rename
;; edits applied per branch, all-or-nothing validation gate,
;; atomic commit (materialize all) or full rollback (drop
;; branches).  Failure injection (invalid edit in one file)
;; and cancel injection (quit mid-edit) must leave every
;; base byte-identical.  Ownership is a scheduling
;; discipline in this prototype: no C struct change, no
;; lock-free concurrency (the global lock remains).
;; Tree-sitter validation is unavailable in this
;; environment; the validator here is a text predicate.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun ws--count-occ (text needle)
  (let ((n 0) (pos 0) (re (regexp-quote needle)))
    (while (string-match re text pos)
      (setq n (1+ n))
      (setq pos (match-end 0)))
    n))

(defun ws--rename-hunks (text from to)
  "Ascending old-coordinate [BEG END REPL] hunks replacing FROM with TO."
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun ws--apply-hunks (snap hunks)
  "Fold ascending old-coordinate HUNKS into SNAP via replace."
  (let ((s snap) (delta 0))
    (dolist (h hunks s)
      (setq s (buffer-snapshot-replace s (+ (aref h 0) delta)
                                       (+ (aref h 1) delta) (aref h 2)))
      (setq delta (+ delta (length (aref h 2)) (- (aref h 0) (aref h 1)))))))

(defun ws--leaf-diff (a b)
  "Positional leaf-hash differences between snapshots A and B."
  (let ((ha (buffer-snapshot-leaf-hashes a))
        (hb (buffer-snapshot-leaf-hashes b))
        (n 0))
    (while (and ha hb)
      (unless (equal (car (car ha)) (car (car hb)))
        (setq n (1+ n)))
      (setq ha (cdr ha) hb (cdr hb)))
    (+ n (abs (- (length (buffer-snapshot-leaf-hashes a))
                (length (buffer-snapshot-leaf-hashes b)))))))

(defun ws--timing ()
  (let* ((nfiles egr--files)
         (bufs (make-vector nfiles nil))
         (bases (make-vector nfiles nil))
         (pre-texts (make-vector nfiles nil)))
    ;; Base files: filler lines, rename target every 10th line.
    (dotimes (f nfiles)
      (let ((buf (get-buffer-create (format "ws-file-%d" f)))
            (parts nil))
        (dotimes (i egr--lines)
          (push (if (zerop (mod i 10))
                    (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
                  (format "/* file %d filler line %d */\n" f i))
                parts))
        (setq parts (nreverse parts))
        (with-current-buffer buf
          (erase-buffer)
          (dolist (tx parts) (insert tx))
          (setq buffer-undo-list nil))
        (aset bufs f buf)
        (aset bases f (buffer-snapshot buf))
        (aset pre-texts f (apply #'concat parts))))
    ;; ---- Owner handoff protocol (focused file 0 stays main) ----
    (let* ((owner (make-vector nfiles 'main))
           (focused 0)
           (denied 0)
           (branch1 nil))
      (cl-labels ((acquire (i)
                     (if (= i focused)
                         (progn (setq denied (1+ denied)) nil)
                       (aset owner i 'worker)
                       (buffer-snapshot-fork (aref bases i))))
                  (reclaim (i)
                    (aset owner i 'main)))
        (egr--check "owner-focus-denied" nil (acquire 0))
        (let ((b1 (acquire 1)))
          (setq branch1 (ws--apply-hunks
                         b1 (ws--rename-hunks (buffer-snapshot-text b1)
                                              "old_func_name"
                                              "new_func_name")))
          (egr--check "owner-branch-edited" t
                      (> (ws--count-occ (buffer-snapshot-text branch1)
                                        "new_func_name") 0))
          (let ((diff (ws--leaf-diff (aref bases 1) branch1)))
            (princ (format "CRDT|workspace-owner|leaf-diff=%d\n" diff)))
          (reclaim 1)
          (egr--check "owner-reclaim-discards" t
                      (equal (buffer-snapshot-text (aref bases 1))
                             (aref pre-texts 1))))
        (let* ((reps 20)
               (t0 (float-time)))
          (dotimes (_ reps)
            (dotimes (f nfiles) (buffer-snapshot-fork (aref bases f))))
          (princ (format "CRDT|workspace-owner|denied=%d|fork-all-ms=%.3f|owner1=%s\n"
                         denied
                         (/ (* 1000.0 (- (float-time) t0)) reps)
                         (aref owner 1))))))
    ;; ---- Speculative workspace transactions ----
    (cl-labels ((run-tx (label from to poison cancel-after)
                  (let* ((pre (mapcar (lambda (b) (buffer-snapshot-text b))
                                      (append bases nil)))
                         (t0 (float-time))
                         (branches (vconcat (mapcar #'buffer-snapshot-fork
                                                    (append bases nil))))
                         (fork-ms (* 1000.0 (- (float-time) t0)))
                         (occs (make-vector nfiles 0))
                         (published 0) (failed nil) (cancelled nil)
                         (edit-ms 0) (commit-ms 0))
                    (condition-case nil
                        (let ((et0 (float-time)))
                          (dotimes (i nfiles)
                            (when (and cancel-after (= i cancel-after))
                              (signal 'quit nil))
                            (let* ((tx (buffer-snapshot-text (aref branches i)))
                                   (occ (ws--count-occ tx from)))
                              (aset occs i occ)
                              (aset branches i
                                    (ws--apply-hunks
                                     (aref branches i)
                                     (ws--rename-hunks tx from to)))
                              (when (= i poison)
                                (let ((tx2 (buffer-snapshot-text
                                            (aref branches i))))
                                  (aset branches i
                                        (buffer-snapshot-replace
                                         (aref branches i)
                                         (length tx2) (length tx2)
                                         "INVALID\n"))))))
                          (setq edit-ms (* 1000.0 (- (float-time) et0)))
                          ;; Validation gate: all or nothing.
                          (dotimes (i nfiles)
                            (let ((tx (buffer-snapshot-text
                                       (aref branches i))))
                              (unless (and (zerop (ws--count-occ tx from))
                                           (= (ws--count-occ tx to)
                                              (aref occs i))
                                           (not (string-match-p
                                                 "INVALID" tx)))
                                (push i failed))))
                          (if failed
                              (setq failed (nreverse failed))
                            (let ((ct0 (float-time)))
                              (dotimes (i nfiles)
                                (aset bases i (aref branches i))
                                (with-current-buffer (aref bufs i)
                                  (let ((buffer-undo-list t))
                                    (erase-buffer)
                                    (insert (buffer-snapshot-text
                                             (aref branches i))))))
                              (setq published nfiles
                                    commit-ms (* 1000.0
                                                 (- (float-time) ct0))))))
                      (quit (setq cancelled t)))
                    (princ (format "CRDT|workspace-tx|run=%s|published=%d|failed=%S|cancelled=%s|fork-ms=%.2f|edit-ms=%.2f|commit-ms=%.2f|bad=%d\n"
                                   label published failed
                                   (if cancelled "yes" "no")
                                   fork-ms edit-ms commit-ms egr--bad))
                    (list published failed cancelled pre))))
      (let ((r1 (run-tx "commit" "old_func_name" "new_func_name" -1 nil)))
        (egr--check "tx1-published" nfiles (nth 0 r1))
        (dotimes (f nfiles)
          (egr--check (format "tx1-live-%d" f) t
                      (equal (with-current-buffer (aref bufs f) (buffer-string))
                             (buffer-snapshot-text (aref bases f))))
          (egr--check (format "tx1-renamed-%d" f) 0
                      (ws--count-occ (buffer-snapshot-text (aref bases f))
                                     "old_func_name"))))
      (let ((r2 (run-tx "rollback" "new_func_name" "final_func_name" 3 nil)))
        (egr--check "tx2-published" 0 (nth 0 r2))
        (egr--check "tx2-failed" '(3) (nth 1 r2))
        (dotimes (f nfiles)
          (egr--check (format "tx2-unchanged-%d" f) t
                      (equal (buffer-snapshot-text (aref bases f))
                             (nth f (nth 3 r2))))))
      (let ((r3 (run-tx "cancel" "new_func_name" "final_func_name" -1 3)))
        (egr--check "tx3-published" 0 (nth 0 r3))
        (egr--check "tx3-cancelled" t (nth 2 r3))
        (dotimes (f nfiles)
          (egr--check (format "tx3-unchanged-%d" f) t
                      (equal (buffer-snapshot-text (aref bases f))
                             (nth f (nth 3 r3)))))))
    (princ (format "CRDT|done|files=%d|bad=%d\n" nfiles egr--bad))))

(ws--timing)
