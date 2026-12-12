;;; merkle_tree.el --- subtree Merkle sync sizing  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 56.  `buffer-snapshot-merkle-sync' hashes
;; every rope node (leaf: sha256 of text; internal: sha256 of
;; concatenated child hashes) and counts characters under new-tree
;; nodes whose hash the old tree lacks, skipping shared subtrees
;; wholesale.  Arms: section 45 fork-root edits vs section 44
;; copy-seeded edits, on a 6000-line base (~500 KB, ~120 leaves).
;;
;; Env: MSK_LINES (default 6000).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/merkle_tree.el

;;; Code:

(defvar msk--bad 0)
(defvar msk--lines (string-to-number (or (getenv "MSK_LINES") "6000")))

(defun msk--check (name ok)
  (unless ok
    (setq msk--bad (1+ msk--bad))
    (princ (format "MSK|FAIL|%s\n" name))))

(let* ((buf (get-buffer-create "msk2-base"))
       (t0 (float-time)))
  (with-current-buffer buf
    (erase-buffer)
    (dotimes (ln msk--lines)
      (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                      ln (1+ ln) ln))))
  (let* ((base-snap (buffer-snapshot buf))
         (base-text (buffer-snapshot-text base-snap))
         (t1 (float-time))
         (self (buffer-snapshot-merkle-sync base-snap base-snap))
         (self-ms (* 1000.0 (- (float-time) t1))))
    (princ (format "MSK|self|transfer=%d|total=%d|same=%S|ms=%.2f|build=%.2f\n"
                   (aref self 0) (aref self 1) (aref self 2) self-ms
                   (* 1000.0 (- t1 t0))))
    (msk--check "self-zero" (and (= (aref self 0) 0) (eq (aref self 2) t)))
    ;; fork arm
    (let* ((cur (buffer-snapshot-fork base-snap))
           (t2 (float-time)))
      (dolist (ln '(5999 3000 0))
        (let* ((name (format "function_%03d" ln))
               (p (string-match (regexp-quote name) base-text)))
          (setq cur (buffer-snapshot-replace
                     cur p (+ p (length name)) (format "renamed_%03d" ln)))))
      (setq cur (buffer-snapshot-replace cur 0 0 "/* speculative */\n"))
      (let* ((res (buffer-snapshot-merkle-sync base-snap cur))
             (ms (* 1000.0 (- (float-time) t2))))
        (princ (format "MSK|fork|transfer=%d|total=%d|same=%S|ms=%.2f\n"
                       (aref res 0) (aref res 1) (aref res 2) ms))
        (setq msk--fork-transfer (aref res 0)
              msk--fork-same (aref res 2))))
    ;; copy arm
    (let* ((t3 (float-time))
           (copy-snap (with-temp-buffer
                        (insert base-text)
                        (goto-char (point-min))
                        (insert "/* speculative */\n")
                        (dolist (ln '(0 3000 5999))
                          (goto-char (point-min))
                          (when (search-forward (format "function_%03d" ln) nil t)
                            (replace-match (format "renamed_%03d" ln) nil t)))
                        (buffer-snapshot)))
           (res (buffer-snapshot-merkle-sync base-snap copy-snap))
           (ms (* 1000.0 (- (float-time) t3))))
      (princ (format "MSK|copy|transfer=%d|total=%d|same=%S|ms=%.2f\n"
                     (aref res 0) (aref res 1) (aref res 2) ms))
      (msk--check "fork-root-differs" (null msk--fork-same))
      (msk--check "fork-cheaper-than-copy" (< msk--fork-transfer (aref res 0))))
    (kill-buffer buf)))

(princ (format "MSK|done|bad=%d\n" msk--bad))
(kill-emacs (if (zerop msk--bad) 0 1))

;;; merkle_tree.el ends here
