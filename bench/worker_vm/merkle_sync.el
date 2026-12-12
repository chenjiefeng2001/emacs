;;; merkle_sync.el --- content-addressed handshake over snapshot leaves  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 55.  Stage N+6's Merkle slice, scoped to
;; what the landed rope supports: `buffer-snapshot-leaf-hashes'
;; fingerprints each rope leaf (sha256 + char count).  A sync
;; handshake exchanges leaf hash sets and transfers only leaves
;; whose hash the peer lacks.  Two edit arms against the same
;; base: section 45 fork-root replaces (shared leaves keep their
;; hashes) vs section 44 copy-seeding into a temp buffer (leaf
;; identities rebuilt, hashes churn).  Sync bytes are the sum of
;; char counts of fork leaves absent from the base set.
;;
;; Env: MSK_LINES (default 600).
;;
;;   taskset -c 4 emacs -Q --batch -l bench/worker_vm/merkle_sync.el

;;; Code:

(require 'cl-lib)

(defvar msk--bad 0)
(defvar msk--lines (string-to-number (or (getenv "MSK_LINES") "600")))

(defun msk--check (name ok)
  (unless ok
    (setq msk--bad (1+ msk--bad))
    (princ (format "MSK|FAIL|%s\n" name))))

(defun msk--root (hashes)
  "Pairwise sha256 Merkle root over HASH strings (hex)."
  (let ((level hashes))
    (while (> (length level) 1)
      (let ((next nil))
        (while level
          (let ((a (car level)))
            (setq level (cdr level))
            (push (if level
                      (progn
                        (prog1 (secure-hash 'sha256 (concat a (car level)))
                          (setq level (cdr level))))
                    a)
                  next)))
        (setq level (nreverse next))))
    (car level)))

(defun msk--handshake (base-hashes other-hashes)
  "Return (CHANGED-COUNT SYNC-CHARS) for OTHER vs BASE leaf sets."
  (let ((base-set (make-hash-table :test #'equal))
        (changed 0)
        (chars 0))
    (dolist (hc base-hashes)
      (puthash (car hc) t base-set))
    (dolist (hc other-hashes)
      (unless (gethash (car hc) base-set)
        (setq changed (1+ changed)
              chars (+ chars (cdr hc)))))
    (list changed chars)))

(defun msk--arm-report (tag base-hashes other-hashes ms)
  (let* ((hs (msk--handshake base-hashes other-hashes))
         (total (apply #'+ (mapcar #'cdr other-hashes))))
    (princ (format (concat "MSK|%s|leaves=%d|changed=%d|sync-chars=%d|"
                           "total-chars=%d|root=%.12s|hash-ms=%.2f\n")
                   tag (length other-hashes) (car hs) (cadr hs) total
                   (msk--root (mapcar #'car other-hashes)) ms))
    hs))

(let* ((buf (get-buffer-create "msk-base"))
       (t0 (float-time))
       (base-hashes nil)
       (base-root nil))
  (with-current-buffer buf
    (erase-buffer)
    (dotimes (ln msk--lines)
      (insert (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                      ln (1+ ln) ln))))
  (let* ((base-snap (buffer-snapshot buf))
         (base-text (buffer-snapshot-text base-snap))
         (t1 (float-time)))
    (setq base-hashes (buffer-snapshot-leaf-hashes base-snap)
          base-root (msk--root (mapcar #'car base-hashes)))
    (princ (format "MSK|base|leaves=%d|chars=%d|root=%.12s|hash-ms=%.2f\n"
                   (length base-hashes)
                   (apply #'+ (mapcar #'cdr base-hashes))
                   base-root (* 1000.0 (- t1 t0))))
    ;; Arm A: fork-root edits (section 45)
    (let* ((cur (buffer-snapshot-fork base-snap))
           (t2 (float-time))
           (p450 (string-match "function_450" base-text))
           (p0 (string-match "function_000" base-text)))
      (setq cur (buffer-snapshot-replace cur p450 (+ p450 12) "renamed_450"))
      (setq cur (buffer-snapshot-replace cur p0 (+ p0 12) "renamed_000"))
      (setq cur (buffer-snapshot-replace cur 0 0 "/* speculative */\n"))
      (let* ((fh (buffer-snapshot-leaf-hashes cur))
             (ms (* 1000.0 (- (float-time) t2)))
             (hs (msk--arm-report "fork" base-hashes fh ms))
             (froot (msk--root (mapcar #'car fh))))
        (msk--check "fork-root-differs" (not (equal froot base-root)))
        ;; Arm B: copy-seeded temp buffer (section 44 method)
        (let* ((t3 (float-time))
               (copy-snap (with-temp-buffer
                            (insert base-text)
                            (goto-char (point-min))
                            (insert "/* speculative */\n")
                            (dolist (ln '(0 450))
                              (goto-char (point-min))
                              (when (search-forward (format "function_%03d" ln) nil t)
                                (replace-match (format "renamed_%03d" ln) nil t)))
                            (buffer-snapshot)))
               (ch (buffer-snapshot-leaf-hashes copy-snap))
               (ms2 (* 1000.0 (- (float-time) t3))))
          (let ((hs2 (msk--arm-report "copy" base-hashes ch ms2)))
            (msk--check "fork-cheaper-than-copy" (< (cadr hs) (cadr hs2)))
            (msk--check "copy-root-differs"
                        (not (equal (msk--root (mapcar #'car ch)) base-root))))))))
  (kill-buffer buf))

(princ (format "MSK|done|bad=%d\n" msk--bad))
(kill-emacs (if (zerop msk--bad) 0 1))

;;; merkle_sync.el ends here
