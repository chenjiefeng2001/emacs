;;; workspace_fork.el --- speculative multi-buffer transactions  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 44.  Stage N+5's speculative branching slice,
;; built only on machinery this branch has already landed: opaque
;; snapshots with a persistent rope (sections 9, 21-25), bounded
;; multi-hunk diffs, isolated worker VMs, and per-VM buffer-local
;; caches (section 43), which are what let a worker switch buffers
;; safely at all.
;;
;; A transaction forks K buffers by snapshot (zero copy: the snapshot
;; shares the immutable rope).  Isolated workers fork each snapshot
;; (section 45: `buffer-snapshot-fork') and apply edits to the fork
;; root with `buffer-snapshot-replace', which shares unchanged
;; subtrees with the base; section 44 seeded temp buffers by copying
;; text instead.  Workers return [BEG END REPLACEMENT] hunks against
;; the fork base.  Commit re-validates every buffer's modiff first
;; and only then applies -- all-or-nothing.  Discard applies nothing.
;; A buffer changed under the fork aborts the whole commit before
;; any buffer is touched.
;;
;; Arms per round, on fresh buffer sets:
;;   commit    fork -> workers edit -> atomic commit; result must
;;             equal the direct arm's text
;;   direct    the same edits applied to the real buffers in
;;             the main thread (baseline)
;;   discard   fork -> workers edit -> drop; buffers must be untouched
;;   conflict  fork -> worker edit -> main edits one buffer underneath
;;             -> commit must abort before touching any buffer
;;
;; Env: WF_K (buffers per set, default 30), WF_ROUNDS (default 2).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/workspace_fork.el

;;; Code:

(defvar wf--k (string-to-number (or (getenv "WF_K") "30")))
(defvar wf--rounds (string-to-number (or (getenv "WF_ROUNDS") "2")))

(defun wf--build-set (tag)
  "Create WF_K buffers named TAG-i with deterministic text.  Return them.
Lines are inserted one by one, as a real buffer accumulates them, so
the snapshot rope has per-line leaves for the diff to anchor on."
  (let ((bufs nil))
    (dotimes (i wf--k)
      (let ((b (get-buffer-create (format "wf-%s-%d" tag i))))
        (with-current-buffer b
          (erase-buffer)
          (dotimes (ln 600)
            (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* file %d line %d */\n"
                            ln (1+ ln) i ln))))
        (push b bufs)))
    (nreverse bufs)))

(defun wf--kill-set (bufs)
  (dolist (b bufs)
    (when (buffer-live-p b)
      (kill-buffer b))))

(defun wf--apply-edits ()
  "The speculative edit: a header line plus two renames, in place.
Rename targets sit far apart in different rope leaves with
untouched leaves between them, which is what lets a leaf-anchored
diff stay local (section 45)."
  (goto-char (point-min))
  (insert "/* speculative */\n")
  (dolist (ln '(0 450))
    (goto-char (point-min))
    (when (search-forward (format "function_%03d" ln) nil t)
      (replace-match (format "renamed_%03d" ln) nil t))))

(defun wf--fork (bufs)
  "Snapshot every buffer in BUFS.  Return (SNAPSHOTS . MS)."
  (let ((t0 (float-time)))
    (cons (mapcar #'buffer-snapshot bufs)
          (* 1000.0 (- (float-time) t0)))))

(defun wf--worker-edit (snap)
  "In an isolated VM: fork SNAP and apply the edits to the fork root.
Section 45: no temp-buffer copy-seeding; `buffer-snapshot-replace'
shares unchanged subtrees with the base, so the returned diff
anchors on untouched leaves.  Offsets are found in the base text
and applied in descending order, then the header insert at 0."
  (let* ((text (buffer-snapshot-text snap))
         (cur (buffer-snapshot-fork snap)))
    (dolist (ln '(450 0))
      (let* ((name (format "function_%03d" ln))
             (p (string-match (regexp-quote name) text)))
        (when p
          (setq cur (buffer-snapshot-replace
                     cur p (+ p (length name))
                     (format "renamed_%03d" ln))))))
    (setq cur (buffer-snapshot-replace cur 0 0 "/* speculative */\n"))
    (buffer-snapshot-diff-hunks snap cur 64)))

(defun wf--run-workers (snaps)
  "Edit every snapshot in isolated threads.  Return (HUNKSETS . MS)."
  (let ((t0 (float-time))
        (hs nil))
    (dolist (snap snaps)
      (push (make-thread (lambda () (wf--worker-edit snap)) "wf-edit" nil t)
            hs))
    (cons (reverse (mapcar #'thread-join hs))
          (* 1000.0 (- (float-time) t0)))))

(defun wf--apply-hunks (buf hunks)
  "Apply ascending 0-based hunks to BUF, last first so offsets hold."
  (with-current-buffer buf
    (let ((delta 0))
      (dolist (h (reverse hunks))
        (let ((beg (aref h 0)) (end (aref h 1)) (rep (aref h 2)))
          (delete-region (1+ beg) (1+ end))
          (goto-char (1+ beg))
          (insert rep)
          (setq delta delta)))
      nil)))

(defun wf--commit (bufs snaps hunksets)
  "All-or-nothing commit.  Return `:ok', or the index that changed."
  (let ((i 0)
        (bad nil))
    (while (and (< i wf--k) (null bad))
      (unless (buffer-snapshot-valid-p (nth i snaps))
        (setq bad i))
      (setq i (1+ i)))
    (if bad
        (cons :conflict bad)
      (dotimes (j wf--k)
        (wf--apply-hunks (nth j bufs) (nth j hunksets)))
      :ok)))

(defun wf--same-text-p (a b)
  (equal (with-current-buffer a (buffer-string))
         (with-current-buffer b (buffer-string))))

(defun wf--round (r)
  (let ((bad 0))
    ;; commit arm
    (let* ((bufs (wf--build-set (format "r%dcommit" r)))
           (forked (wf--fork bufs))
           (snaps (car forked))
           (workers (wf--run-workers snaps))
           (hunksets (car workers))
           (t0 (float-time))
           (res (wf--commit bufs snaps hunksets))
           (commit-ms (* 1000.0 (- (float-time) t0))))
      (unless (eq res :ok)
        (setq bad (1+ bad)))
      ;; direct arm on a twin set
      (let ((twin (wf--build-set (format "r%ddirect" r)))
            (twin-snaps nil)
            (t0 (float-time))
            (mismatches 0)
            (lineage-hunks 0))
        (setq twin-snaps (mapcar #'buffer-snapshot twin))
        (dolist (b twin)
          (with-current-buffer b (wf--apply-edits)))
        (let ((direct-ms (* 1000.0 (- (float-time) t0))))
          (dotimes (i wf--k)
            (setq lineage-hunks
                  (+ lineage-hunks
                     (length (buffer-snapshot-diff-hunks
                              (nth i twin-snaps)
                              (buffer-snapshot (nth i twin)) 64))))
            (unless (wf--same-text-p (nth i bufs) (nth i twin))
              (setq mismatches (1+ mismatches))))
          (princ (format (concat "WF|r%d|commit|k=%d|fork=%.2f|workers=%.2f|"
                                 "commit=%.2f|direct=%.2f|nhunks=%d|"
                                 "lineage-hunks=%d|mismatch=%d|bad=%d\n")
                         r wf--k (cdr forked) (cdr workers) commit-ms
                         direct-ms
                         (apply #'+ (mapcar (lambda (hs) (length hs)) hunksets))
                         lineage-hunks
                         mismatches bad))
          (setq bad (+ bad mismatches))
          (wf--kill-set twin)))
      (wf--kill-set bufs))
    ;; discard arm: fork, edit, drop -- buffers untouched
    (let* ((bufs (wf--build-set (format "r%ddiscard" r)))
           (snaps (car (wf--fork bufs)))
           (_workers (wf--run-workers snaps))
           (untouched 0))
      (dotimes (i wf--k)
        (when (buffer-snapshot-valid-p (nth i snaps))
          (setq untouched (1+ untouched))))
      (princ (format "WF|r%d|discard|k=%d|untouched=%d|bad=%d\n"
                     r wf--k untouched (if (= untouched wf--k) 0 1)))
      (unless (= untouched wf--k)
        (setq bad (1+ bad)))
      (wf--kill-set bufs))
    ;; conflict arm: one buffer changes under the fork
    (let* ((bufs (wf--build-set (format "r%dconflict" r)))
           (snaps (car (wf--fork bufs)))
           (hunksets (car (wf--run-workers snaps)))
           (victim (nth 1 bufs))
           (before0 (with-current-buffer (car bufs) (buffer-string)))
           (res (progn
                  (with-current-buffer victim (insert "x"))
                  (wf--commit bufs snaps hunksets)))
           (aborted (and (consp res) (eq (car res) :conflict) (= (cdr res) 1)))
           (first-unchanged (equal (with-current-buffer (car bufs) (buffer-string))
                                   before0)))
      (princ (format "WF|r%d|conflict|k=%d|aborted=%S|first-unchanged=%S|bad=%d\n"
                     r wf--k aborted first-unchanged
                     (if (and aborted first-unchanged) 0 1)))
      (unless (and aborted first-unchanged)
        (setq bad (1+ bad)))
      (wf--kill-set bufs))
    bad))

(let ((bad 0))
  (dotimes (r wf--rounds)
    (setq bad (+ bad (wf--round (1+ r)))))
  (princ (format "WF|done|rounds=%d|k=%d|bad=%d\n" wf--rounds wf--k bad))
  (kill-emacs (if (zerop bad) 0 1)))

;;; workspace_fork.el ends here
