;;; egwalk_isosvc.el --- persistent patch-validation service  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 116.  One long-lived child Emacs
;; validates patches over a file protocol: parent appends
;; "PATCH <file>" lines to a request file; child polls it,
;; validates (section 113 contract), appends verdict lines
;; to an output file; "CRASH" kills the child, parent
;; detects death and respawns.  (stdin/read-char proved
;; unusable for batch children here; files sidestep it.)
;; Amortizes the section 113 cold-spawn cost (~0.5 s/patch)
;; to one spawn for the batch.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--patches (string-to-number (or (getenv "CRDT_PATCHES") "20")))
(defvar egr--poll-sec (/ (float (string-to-number (or (getenv "CRDT_POLL_MS") "10"))) 1000.0))
(defvar egr--polls 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defconst isosvc--worker-src
  ";;; isosvc-worker.el --- generated -*- lexical-binding: t; -*-
(defun iso--validate (text hunks budget)
  (cond
   ((> (length hunks) budget) 'budget)
   (t (let ((prev-end 0) (ok t) (reason nil))
        (dolist (h hunks)
          (cond
           ((not (and (vectorp h) (= (length h) 3)))
            (setq ok nil reason 'shape))
           ((not (and (integerp (aref h 0)) (integerp (aref h 1))
                      (stringp (aref h 2))))
            (setq ok nil reason 'shape))
           ((not (and (<= 0 (aref h 0)) (<= (aref h 0) (aref h 1))
                      (<= (aref h 1) (length text))))
            (setq ok nil reason 'bounds))
           ((< (aref h 0) prev-end) (setq ok nil reason 'order))
           (t (setq prev-end (aref h 1)))))
        (or ok reason)))))
(defun iso--apply (text hunks)
  (let ((out \"\") (pos 0))
    (dolist (h hunks)
      (setq out (concat out (substring text pos (aref h 0)) (aref h 2))
            pos (aref h 1)))
    (concat out (substring text pos))))
(let* ((req-file (nth 0 command-line-args-left))
       (out-file (nth 1 command-line-args-left))
       (consumed 0)
       (verdicts nil))
  (while t
    (sleep-for 0.01)
    (when (file-exists-p req-file)
      (let* ((content (with-temp-buffer
                        (insert-file-contents req-file)
                        (buffer-substring-no-properties (point-min) (point-max))))
             (total (length content)))
        (when (> total consumed)
          (let ((fresh (substring content consumed)))
            (setq consumed total)
            (dolist (line (split-string fresh \"\\n\" t))
              (cond
               ((equal line \"CRASH\") (with-temp-file (concat out-file \".tmp\") (insert (mapconcat #'identity (reverse verdicts) \"\\n\")) (when verdicts (insert \"\\n\"))) (rename-file (concat out-file \".tmp\") out-file t) (kill-emacs 1))
               ((string-prefix-p \"PATCH \" line)
                (let* ((data (with-temp-buffer
                               (insert-file-contents (substring line 6))
                               (goto-char (point-min))
                               (read (current-buffer))))
                       (text (nth 0 data)) (hunks (nth 1 data))
                       (verdict (iso--validate text hunks 100)))
                  (push (if (eq verdict t)
                            (concat \"OK \" (secure-hash 'sha256
                                                        (iso--apply text hunks)))
                          (format \"REJECT %s\" verdict))
                        verdicts))))))
          (with-temp-file (concat out-file \".tmp\")
            (insert (mapconcat #'identity (reverse verdicts) \"\\n\"))
            (when verdicts (insert \"\\n\"))) (rename-file (concat out-file \".tmp\") out-file t)))))
)")

(defun isosvc--write-lines (path lines)
  ;; Atomic via temp+rename: readers never see a torn file.
  (with-temp-file (concat path ".tmp")
    (insert (mapconcat #'identity lines "\n"))
    (when lines (insert "\n")))
  (rename-file (concat path ".tmp") path t))

(defvar isosvc--spawns 0)

(defun isosvc--spawn (worker-file req-file out-file)
  (setq isosvc--spawns (1+ isosvc--spawns))
  (make-process
   :name "isosvc"
   :buffer (generate-new-buffer " isosvc-err")
   :noquery t
   :command (list (expand-file-name invocation-name invocation-directory)
                  "-Q" "--batch" "-l" worker-file
                  req-file out-file)))

(defun isosvc--out-lines (out-file)
  (if (file-exists-p out-file)
      (with-temp-buffer
        (insert-file-contents out-file)
        (split-string (buffer-substring-no-properties (point-min) (point-max))
                      "\n" t))
    nil))

(defun isosvc--await (proc out-file seen deadline)
  "Next verdict line after SEEN, or 'died/'timeout."
  (let ((t0 (float-time)) (result nil))
    (while (and (null result) (< (- (float-time) t0) deadline))
      (setq egr--polls (1+ egr--polls))
      (let ((lines (isosvc--out-lines out-file)))
        (if (> (length lines) seen)
            (setq result (cons (nth seen lines) (1+ seen)))
          (if (process-live-p proc)
              (sleep-for egr--poll-sec)
            ;; Dead: settle briefly and re-read once -- the
            ;; child's final flush may land after a truncated
            ;; sighting of the verdict file.
            (sleep-for 0.05)
            (let ((lines2 (isosvc--out-lines out-file)))
              (setq result (if (> (length lines2) seen)
                               (cons (nth seen lines2) (1+ seen))
                             'died)))))))
    (or result 'timeout)))

(let* ((dir (make-temp-file "isosvc" t))
       (worker (expand-file-name "worker.el" dir))
       (req-file (expand-file-name "req.txt" dir))
       (patch-file (expand-file-name "patch.el" dir))
       (out-file (expand-file-name "verdicts.txt" dir))
       (text "hello old_func_name world old_func_name end")
       (good '([6 19 "new_func_name"] [26 39 "new_func_name"]))
       (expected-hash (secure-hash
                       'sha256 "hello new_func_name world new_func_name end"))
       (req-lines nil)
       (seen 0))
  (with-temp-file worker (insert isosvc--worker-src))
  (isosvc--write-lines req-file nil)
  (let ((proc (isosvc--spawn worker req-file out-file))
        (t-batch (float-time))
        (all-ok t))
    (cl-labels ((send-line (line)
                  (setq req-lines (append req-lines (list line)))
                  (isosvc--write-lines req-file req-lines))
                (next-verdict (p)
                  (let ((v (isosvc--await p out-file seen 10)))
                    (if (consp v)
                        (progn (setq seen (cdr v)) (car v))
                      v))))
      ;; 20 patches over one spawn.
      (dotimes (k egr--patches)
        (with-temp-file patch-file
          (insert (format "%S" (list text good))))
        (send-line (concat "PATCH " patch-file))
        (let ((v (next-verdict proc)))
          (unless (equal v (format "OK %s" expected-hash))
            (setq all-ok nil)
            (princ (format "CRDT|FAIL|isosvc-batch-%d|got=%S\n" k v)))))
      (egr--check "isosvc-batch-all-ok" t all-ok)
      (egr--check "isosvc-one-spawn" 1 isosvc--spawns)
      (princ (format "CRDT|isosvc-batch|patches=%d|sec=%.3f\n"
                     egr--patches (- (float-time) t-batch)))
      ;; Malformed patch on the same child.
      (with-temp-file patch-file
        (insert (format "%S" (list text '([0 9999 "x"])))))
      (send-line (concat "PATCH " patch-file))
      (egr--check "isosvc-reject" "REJECT bounds" (next-verdict proc))
      ;; Crash the child; parent detects death and respawns.
      (send-line "CRASH")
      (let ((t0 (float-time)))
        (while (and (process-live-p proc) (< (- (float-time) t0) 5))
          (sleep-for 0.01))
        (egr--check "isosvc-child-died" nil (process-live-p proc)))
      (let ((proc2 (isosvc--spawn worker req-file out-file)))
        (setq seen 0
              req-lines nil)
        (isosvc--write-lines req-file nil)
        (isosvc--write-lines out-file nil)
        (with-temp-file patch-file
          (insert (format "%S" (list text good))))
        (send-line (concat "PATCH " patch-file))
        (egr--check "isosvc-after-respawn"
                    (format "OK %s" expected-hash)
                    (next-verdict proc2))
        (egr--check "isosvc-spawns" 2 isosvc--spawns)
        (process-send-string proc2 "")
        (delete-process proc2)
      ;; Pipelined batch: 20 distinct patches submitted at once
    ;; on a fresh spawn, verdicts awaited in order.
    (let ((proc3 (isosvc--spawn worker req-file out-file)))
      (setq seen 0
            req-lines nil)
      (isosvc--write-lines req-file nil)
      (isosvc--write-lines out-file nil)
      (dotimes (k egr--patches)
        (with-temp-file (expand-file-name (format "patch%d.el" k) dir)
          (insert (format "%S"
                          (list text
                                (list (vector 6 19 (format "new%d_func_name" k))
                                      (vector 26 39
                                              (format "new%d_func_name" k))))))))
      (let ((t0 (float-time)) (ok t))
        (dotimes (k egr--patches)
          (setq req-lines
                (append req-lines
                        (list (format "PATCH %s"
                                      (expand-file-name
                                       (format "patch%d.el" k) dir))))))
        (isosvc--write-lines req-file req-lines)
        (dotimes (k egr--patches)
          (let* ((exp-text (replace-regexp-in-string
                            "old_func_name"
                            (format "new%d_func_name" k) text))
                 (v (next-verdict proc3)))
            (unless (equal v (format "OK %s"
                                     (secure-hash 'sha256 exp-text)))
              (setq ok nil)
              (princ (format "CRDT|FAIL|isosvc-pipe-%d|got=%S\n" k v)))))
        (egr--check "isosvc-pipe-ok" t ok)
        (princ (format "CRDT|isosvc-pipe|patches=%d|sec=%.3f\n"
                       egr--patches (- (float-time) t0))))
      (send-line "CRASH")
      (sleep-for 0.3)
      (egr--check "isosvc-pipe-child-died" nil (process-live-p proc3)))
    ;; Crash mid-batch: 5 verdicts land, CRASH line kills the
    ;; child, parent respawns and resubmits only the rest.
    (let ((proc4 (isosvc--spawn worker req-file out-file)))
      (setq seen 0
            req-lines nil)
      (isosvc--write-lines req-file nil)
      (isosvc--write-lines out-file nil)
      (dotimes (k 5)
        (setq req-lines
              (append req-lines
                      (list (format "PATCH %s"
                                    (expand-file-name
                                     (format "patch%d.el" k) dir))))))
      (setq req-lines (append req-lines (list "CRASH")))
      (dotimes (k 15)
        (setq req-lines
              (append req-lines
                      (list (format "PATCH %s"
                                    (expand-file-name
                                     (format "patch%d.el" (+ k 5)) dir))))))
      (isosvc--write-lines req-file req-lines)
      (let ((ok t))
        (dotimes (k 5)
          (let* ((exp-text (replace-regexp-in-string
                            "old_func_name"
                            (format "new%d_func_name" k) text))
                 (v (next-verdict proc4)))
            (unless (equal v (format "OK %s"
                                     (secure-hash 'sha256 exp-text)))
              (setq ok nil)
              (princ (format "CRDT|FAIL|isosvc-rec-%d|got=%S\n" k v)))))
        (egr--check "isosvc-recovery-first5" t ok))
      (let ((t0 (float-time)))
        (while (and (process-live-p proc4) (< (- (float-time) t0) 5))
          (sleep-for 0.01))
        (egr--check "isosvc-recovery-died" nil (process-live-p proc4)))
      (let ((proc5 (isosvc--spawn worker req-file out-file)))
        (setq seen 0
              req-lines nil)
        (isosvc--write-lines req-file nil)
        (isosvc--write-lines out-file nil)
        (dotimes (k 15)
          (setq req-lines
                (append req-lines
                        (list (format "PATCH %s"
                                      (expand-file-name
                                       (format "patch%d.el" (+ k 5)) dir))))))
        (isosvc--write-lines req-file req-lines)
        (let ((ok t))
          (dotimes (k 15)
            (let* ((exp-text (replace-regexp-in-string
                              "old_func_name"
                              (format "new%d_func_name" (+ k 5)) text))
                   (v (next-verdict proc5)))
              (unless (equal v (format "OK %s"
                                       (secure-hash 'sha256 exp-text)))
                (setq ok nil)
                (princ (format "CRDT|FAIL|isosvc-rec2-%d|got=%S\n" k v)))))
          (egr--check "isosvc-recovery-rest" t ok))
        (send-line "CRASH")
        (sleep-for 0.3)))))
    (delete-directory dir t)
    (princ (format "CRDT|isosvc-polls|poll-ms=%.1f|total=%d|bad=%d\n"
                 (* egr--poll-sec 1000.0) egr--polls egr--bad))
  (princ (format "CRDT|done|bad=%d\n" egr--bad))))
