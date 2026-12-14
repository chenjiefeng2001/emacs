;;; egwalk_ropeinc.el --- incremental rope maintenance --- -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 123.  The gap buffer already carries
;; an incrementally maintained rope (buffer_rope_sync /
;; buffer_rope_before_change / buffer_rope_after_change):
;; once a first snapshot builds it, hooked edits apply
;; split/join to the rope and snapshots are O(1) forks.
;; This bench prices the four regimes: cold rebuild O(n)
;; on first snapshot, warm fork with no edits, edit+
;; snapshot loop (incremental: cost should not scale with
;; buffer size), and a fragmentation probe (many 1-char
;; inserts, then leaves/rebuild check).  Rebuild counts
;; come from `buffer-snapshot-rope-rebuilds'.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--iters (string-to-number (or (getenv "CRDT_ITERS") "2000")))
(defvar egr--sizes (list 20000 200000 2000000))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun r123--make-buffer (name size)
  (let* ((unit "/* filler line for rope bench */\n")
         (text (apply #'concat (make-list (/ size (length unit)) unit)))
         (buf (get-buffer-create name)))
    (with-current-buffer buf
      (erase-buffer)
      (setq buffer-undo-list nil)
      (insert text))
    (cons buf (buffer-size buf))))

(defun r123--rebuilds () (buffer-snapshot-rope-rebuilds))

(dolist (size egr--sizes)
  (let* ((made (r123--make-buffer (format "rope123-%d" size) size))
         (buf (car made)) (actual (cdr made)))
    ;; Cold: first snapshot rebuilds the rope from the gap buffer.
    (let* ((r0 (r123--rebuilds))
           (t0 (float-time))
           (snap (buffer-snapshot buf))
           (cold-ms (* 1000.0 (- (float-time) t0)))
           (leaves (buffer-snapshot-rope-leaves snap)))
      (egr--check (format "rope123-cold-rebuilds-%d" size)
                  1 (- (r123--rebuilds) r0))
      (egr--check (format "rope123-cold-text-%d" size)
                  t (equal (buffer-snapshot-text snap)
                           (with-current-buffer buf (buffer-string))))
      (princ (format "CRDT|rope123-cold|size=%d|ms=%.3f|leaves=%d|bad=%d\n"
                     actual cold-ms leaves egr--bad)))
      ;; Warm: no edits, repeated snapshots are forks.
      (let ((r1 (r123--rebuilds)) (t1 (float-time)) (last nil))
        (dotimes (_ 50) (setq last (buffer-snapshot buf)))
        (setq t1 (float-time))
        (dotimes (_ 2000) (setq last (buffer-snapshot buf)))
        (egr--check (format "rope123-warm-rebuilds-%d" size)
                    0 (- (r123--rebuilds) r1))
        (egr--check (format "rope123-warm-text-%d" size)
                    t (equal (buffer-snapshot-text last)
                             (with-current-buffer buf (buffer-string))))
        (princ (format "CRDT|rope123-warm|size=%d|us-per=%.2f|bad=%d\n"
                       actual
                       (* 500.0 (- (float-time) t1)) egr--bad)))
      ;; Incremental: 1-char insert + snapshot, at mid-buffer.
      (let ((r2 (r123--rebuilds)) (t2 (float-time)) (last nil)
            (mid (+ (point-min) (/ actual 2))))
        (with-current-buffer buf
          (dotimes (_ egr--iters)
            (goto-char mid)
            (insert "x")
            (setq last (buffer-snapshot buf))))
        (let ((incr-us (* (/ 1000000.0 egr--iters) (- (float-time) t2)))
              (d (- (r123--rebuilds) r2)))
          (egr--check (format "rope123-incr-rebuilds-%d" size) 0 d)
          (egr--check (format "rope123-incr-text-%d" size)
                      t (equal (buffer-snapshot-text last)
                               (with-current-buffer buf (buffer-string))))
          (princ (format "CRDT|rope123-incr|size=%d|iters=%d|us-per=%.2f|rebuilds=%d|leaves=%d|bad=%d\n"
                         actual egr--iters incr-us d
                         (buffer-snapshot-rope-leaves last) egr--bad)))
      (kill-buffer buf))))

;; Fragmentation: many single-char inserts at one spot, no
;; snapshots in between; report leaf count and whether the
;; next snapshot had to rebuild (rope dropped at leaf limit).
(let* ((made (r123--make-buffer "rope123-frag" 20000))
       (buf (car made)))
  (buffer-snapshot buf)
  (with-current-buffer buf
    (dotimes (_ 5000)
      (goto-char 100)
      (insert "y")))
  (let* ((r3 (r123--rebuilds)) (t3 (float-time))
         (snap (buffer-snapshot buf))
         (fin-ms (* 1000.0 (- (float-time) t3)))
         (d (- (r123--rebuilds) r3)))
    (egr--check "rope123-frag-text"
                t (equal (buffer-snapshot-text snap)
                         (with-current-buffer buf (buffer-string))))
    (princ (format "CRDT|rope123-frag|edits=5000|final-ms=%.3f|rebuilds=%d|leaves=%d|bad=%d\n"
                   fin-ms d (buffer-snapshot-rope-leaves snap) egr--bad)))
  (kill-buffer buf))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
