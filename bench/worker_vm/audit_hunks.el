;;; audit_hunks.el --- adversarial audit probes for buffer-snapshot-diff-hunks. -*- lexical-binding: t; -*-
;;
;; Run under the worker build:
;;   ./src/emacs -Q --batch -L test/src -l bench/worker_vm/audit_hunks.el
;;
;; Exits non-zero on the first inconsistency.  Deterministic seed.

(require 'cl-lib)

(defun ah--apply (text hunks)
  "Apply HUNKS (old-text offsets) to TEXT."
  (let ((delta 0))
    (dolist (hunk hunks text)
      (let ((beg (aref hunk 0))
            (end (aref hunk 1))
            (repl (aref hunk 2)))
        (setq text (concat (substring text 0 (+ beg delta))
                           repl
                           (substring text (+ end delta)))
              delta (+ delta (- (length repl) (- end beg))))))))

(defun ah--check (tag got want)
  (unless (equal got want)
    (error "AUDIT FAIL %s: got %S want %S" tag got want)))

(defun ah--check-hunks (tag old-text new-text hunks limit)
  (let ((last 0))
    (unless (<= (length hunks) limit)
      (error "AUDIT FAIL %s: %d hunks exceed limit %d"
             tag (length hunks) limit))
    (dolist (hunk hunks)
      (let ((beg (aref hunk 0))
            (end (aref hunk 1))
            (repl (aref hunk 2)))
        (unless (and (<= last beg) (<= beg end) (<= end (length old-text))
                     (or (< beg end) (> (length repl) 0)))
          (error "AUDIT FAIL %s: bad hunk %S after %d" tag hunk last))
        (setq last end)))
    (ah--check (format "%s apply" tag)
               (ah--apply old-text hunks) new-text)))

(defun ah--insert-piece ()
  (let ((pieces ["x" "q" "\n" "é" "飞" "😀" "ab" "中语"]))
    (aref pieces (random (length pieces)))))

;; 1. A few edits among large shared leaves: three bounded hunks, and
;;    LIMIT 1 must equal the established single-span API.
(with-temp-buffer
  (insert (make-string (* 8 4096) ?a))
  (let* ((s1 (buffer-snapshot))
         (text1 (buffer-snapshot-text s1))
         (spots (list 4096 (* 4 4096) (* 7 4096)))
         (delta 0))
    (dolist (spot spots)
      (goto-char (1+ (+ spot delta)))
      (insert "X")
      (setq delta (1+ delta)))
    (let* ((s2 (buffer-snapshot))
           (text2 (buffer-snapshot-text s2))
           (h16 (buffer-snapshot-diff-hunks s1 s2 16))
           (h1 (buffer-snapshot-diff-hunks s1 s2 1)))
      (ah--check 'three-hunks (length h16) 3)
      (ah--check-hunks 'three-hunks text1 text2 h16 16)
      (ah--check 'limit-1-is-single-span h1 (list (buffer-snapshot-diff s1 s2)))
      (ah--check-hunks 'limit-1 text1 text2 h1 1))))
(princ "AUDIT ok: three edits in shared leaves, LIMIT 1 span\n")

;; 2. Random edit batches: every limit is bounded and applies exactly.
(random "audit-hunks-seed")
(with-temp-buffer
  (insert "seed text\n")
  (let* ((prev (buffer-snapshot))
         (prev-text (buffer-snapshot-text prev))
         (steps 0))
    (dotimes (_ 800)
      (setq steps (1+ steps))
      (let ((batch (1+ (random 8))))
        (dotimes (_ batch)
          (let* ((len (buffer-size))
                 (op (random 4)))
            (pcase op
              (0
               (goto-char (1+ (random (1+ len))))
               (insert (ah--insert-piece)))
              (1
               (when (> len 0)
                 (let ((beg (random len)))
                   (delete-region (1+ beg)
                                  (1+ (min len (+ beg 1 (random 24))))))))
              (2
               (when (> len 0)
                 (let ((beg (random len)))
                   (delete-region (1+ beg)
                                  (1+ (min len (+ beg 1 (random 24)))))
                   (goto-char (1+ beg))
                   (insert (ah--insert-piece)))))
              (3
               (goto-char (if (zerop (random 2)) (point-min) (point-max)))
               (insert (ah--insert-piece))))))
        (let* ((cur (buffer-snapshot))
               (cur-text (buffer-snapshot-text cur)))
          (dolist (limit '(1 2 3 6 16 64))
            (let ((hunks (buffer-snapshot-diff-hunks prev cur limit)))
              (ah--check-hunks (format "batch limit %d" limit)
                               prev-text cur-text hunks limit)))
          (ah--check 'reverse-apply
                     (ah--apply cur-text
                                (buffer-snapshot-diff-hunks cur prev 16))
                     prev-text)
          (setq prev cur
                prev-text cur-text))))
    (princ (format "AUDIT ok: %d random batches, six limits each\n" steps))))

;; 3. Large text, many scattered edits, bounded diff stays usable.
(with-temp-buffer
  (insert (make-string 1000000 ?a))
  (let* ((s0 (buffer-snapshot))
         (text0 (buffer-snapshot-text s0)))
    (dotimes (i 2000)
      (goto-char (1+ (% (* i 487) (buffer-size))))
      (insert (ah--insert-piece)))
    (let* ((s1 (buffer-snapshot))
           (text1 (buffer-snapshot-text s1))
           (hunks (buffer-snapshot-diff-hunks s0 s1 16)))
      (ah--check-hunks 'large text0 text1 hunks 16)
      (princ (format "AUDIT ok: 1M chars, 2000 edits, %d hunks ≤ 16\n"
                     (length hunks)))))
  (let* ((s0 (buffer-snapshot))
         (text0 (buffer-snapshot-text s0)))
    (erase-buffer)
    (insert text0)
    (let* ((s1 (buffer-snapshot))
           (text1 (buffer-snapshot-text s1))
           (hunks (buffer-snapshot-diff-hunks s0 s1 16)))
      (ah--check 'rebuild-no-diff hunks nil))))
(princ "AUDIT ok: 1M rebuild without text change yields nil\n")

;; 4. Killed source snapshot plus GC, then bounded diff against a live one.
(let (dead dead-text)
  (with-temp-buffer
    (insert (make-string 20000 ?k))
    (setq dead (buffer-snapshot)
          dead-text (buffer-snapshot-text dead)))
  (garbage-collect)
  (with-temp-buffer
    (insert (make-string 30000 ?l))
    (let* ((live (buffer-snapshot))
           (live-text (buffer-snapshot-text live))
           (hunks (buffer-snapshot-diff-hunks dead live 16)))
      (ah--check-hunks 'killed dead-text live-text hunks 16))))
(princ "AUDIT ok: killed snapshot after GC\n")

(princ "AUDIT HUNKS ALL OK\n")
