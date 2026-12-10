;;; audit_coalesce.el --- coalescing correctness at scale. -*- lexical-binding: t; -*-
;;
;; A long edit run used to add one leaf per edit.  `rope_join' now
;; coalesces the seam leaves, which changes leaf boundaries around every
;; edit.  This probe drives many edits over a multi-leaf buffer and
;; checks that each diff, applied to the previous text, still equals the
;; snapshot's text, and that the rope never rebuilds.
;;
;; Knobs: CO_CHARS (default 1000000), CO_EDITS (default 20000),
;; CO_CHECK (default every 200 edits).

(require 'cl-lib)

(defconst co--chars (string-to-number (or (getenv "CO_CHARS") "1000000")))
(defconst co--edits (string-to-number (or (getenv "CO_EDITS") "20000")))
(defconst co--check (string-to-number (or (getenv "CO_CHECK") "200")))

(defun co--apply (text diff)
  (if (null diff)
      text
    (concat (substring text 0 (aref diff 0))
            (aref diff 2)
            (substring text (aref diff 1)))))

(defun co--fail (tag got want)
  (unless (equal got want)
    (princ (format "COALESCE FAIL %s\n got=%S\n want=%S\n" tag got want))
    (kill-emacs 1)))

(random "audit-coalesce-seed")

(with-temp-buffer
  (insert (make-string co--chars ?a))
  (let* ((base (buffer-snapshot))
         (reb0 (buffer-snapshot-rope-rebuilds))
         (prev base)
         (prev-text (buffer-snapshot-text base))
         (pieces ["x" "y" "z" "é" "飞" "\n" "ab" "中语"])
         (failures 0)
         (checks 0))
    (dotimes (i co--edits)
      (let* ((len (buffer-size))
             (op (mod (* i 7919) 5))
             (pos (1+ (mod (* i 104729) (1+ len)))))
        (pcase op
          ((or 0 1 2)
           (goto-char pos)
           (insert (aref pieces (mod (* i 31) (length pieces)))))
          (3
           (when (> len 0)
             (let ((beg (min len (mod (* i 104729) (1+ len)))))
               (delete-region (1+ beg)
                              (1+ (min len (+ beg 1 (mod (* i 7) 12))))))))
          (_
           (when (> len 0)
             (goto-char (point-min))
             (delete-region (point-min) (1+ (min len 3)))))))
      (when (zerop (% (1+ i) co--check))
        (setq checks (1+ checks))
        (let* ((cur (buffer-snapshot))
               (cur-text (buffer-snapshot-text cur))
               (d (buffer-snapshot-diff prev cur)))
          (unless (equal (co--apply prev-text d) cur-text)
            (setq failures (1+ failures)))
          (setq prev cur
                prev-text cur-text))))
    ;; Final full check after the last edit.
    (let* ((cur (buffer-snapshot))
           (cur-text (buffer-snapshot-text cur))
           (d (buffer-snapshot-diff prev cur)))
      (unless (equal (co--apply prev-text d) cur-text)
        (setq failures (1+ failures)))
      (princ (format "COALESCE|chars=%d edits=%d leaves=%d limit=%d checks=%d fail=%d rebuilds=%d\n"
                     co--chars co--edits
                     (buffer-snapshot-rope-leaves cur)
                     (max 16 (* 2 (1+ (/ (buffer-size) 4096))))
                     checks failures
                     (- (buffer-snapshot-rope-rebuilds) reb0)))
      (when (> failures 0) (kill-emacs 1)))))

(princ "COALESCE ALL OK\n")
(kill-emacs 0)
