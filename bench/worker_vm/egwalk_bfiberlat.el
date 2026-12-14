;;; egwalk_bfiberlat.el --- bfiber cancellation latency -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 185.  Bytecode-fiber analogue of
;; section 122 (CPS fiber cancel latency): fibers check
;; a shared cancel cell at each hunk (body-side, like
;; section 112); main sets the cell after 0-4 pre-steps
;; and steps fibers one resume at a time, timing per
;; fiber from cancel-set to its done return.  Bodies are
;; byte-compiled (the production mode; section 176
;; measured compiled CPS at p50 0.0105 ms, N=8).
;; Yield points sit inside no condition-case/catch
;; (section 182 restriction), only under the cell test.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))
(defvar egr--rounds (string-to-number (or (getenv "CRDT_ROUNDS") "30")))

(defvar bf--states nil)
(defvar bf--cur 0)
(defvar bf--cell nil)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bf--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun bf--stats (vals)
  (let ((sorted (sort (copy-sequence vals) #'<))
        (n (length vals)))
    (list (nth 0 sorted)
          (nth (/ n 2) sorted)
          (nth (min (1- n) (floor (* 0.95 n))) sorted)
          (nth (1- n) sorted))))

(defconst bf--body
  (byte-compile
   '(lambda ()
      (let* ((st (aref bf--states bf--cur))
             (br (aref st 0))
             (idx (aref st 1))
             (hunks (aref st 2))
             (snap (aref br idx))
             (delta 0)
             (i 0)
             (n (length hunks)))
        (while (and (< i n) (not (car bf--cell)))
          (let ((h (aref hunks i)))
            (setq snap (buffer-snapshot-replace
                        snap (+ (aref h 0) delta)
                        (+ (aref h 1) delta) (aref h 2)))
            (setq delta (+ delta (length (aref h 2))
                           (- (aref h 0) (aref h 1))))
            (aset br idx snap)
            (crdt--bfiber-yield idx))
          (setq i (1+ i)))
        (if (< i n) 'cancelled 'done)))))

(let* ((nfiles egr--files)
       (bufs (make-vector nfiles nil))
       (bases (make-vector nfiles nil))
       (orig-texts (make-vector nfiles nil))
       (all-hunks nil)
       (lat-all nil)
       (results-ok t)
       (branches-ok t))
  (dotimes (f nfiles)
    (let ((buf (get-buffer-create (format "bfiberlat-file-%d" f)))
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
      (aset orig-texts f (apply #'concat parts))
      (push (bf--rename-hunks (aref orig-texts f)
                              "old_func_name" "new_func_name")
            all-hunks)))
  (setq all-hunks (nreverse all-hunks)
        bf--states (make-vector nfiles nil))
  (dotimes (round egr--rounds)
    (let* ((branches (vconcat (mapcar #'buffer-snapshot-fork
                                      (append bases nil))))
           (fibers (make-vector nfiles nil))
           (pre (mod round 5)))
      (setq bf--cell (list nil))
      (dotimes (f nfiles)
        (aset bf--states f (vector branches f (vconcat (nth f all-hunks))))
        (aset fibers f (crdt--bfiber-new bf--body)))
      (dotimes (f nfiles)
        (setq bf--cur f)
        (dotimes (_ pre) (crdt--bfiber-resume (aref fibers f))))
      (let ((pre-texts (mapcar #'buffer-snapshot-text
                               (append branches nil))))
        (let ((t0 (float-time)))
          (setcar bf--cell t)
          (dotimes (f nfiles)
            (setq bf--cur f)
            (let ((r (crdt--bfiber-resume (aref fibers f))))
              (push (* 1000.0 (- (float-time) t0)) lat-all)
              (unless (equal r '(done cancelled))
                (setq results-ok nil))))
          (dotimes (f nfiles)
            (unless (equal (nth f pre-texts)
                           (buffer-snapshot-text (aref branches f)))
              (setq branches-ok nil))
            (crdt--bfiber-free (aref fibers f)))))))
  (egr--check "bfiberlat-results" t results-ok)
  (egr--check "bfiberlat-branches-frozen" t branches-ok)
  (dotimes (f nfiles)
    (egr--check (format "bfiberlat-base-intact-%d" f)
                (aref orig-texts f)
                (buffer-snapshot-text (aref bases f))))
  (let ((st (bf--stats lat-all)))
    (princ (format "CRDT|bfiberlat|rounds=%d|fibers=%d|n=%d|min-ms=%.4f|p50-ms=%.4f|p95-ms=%.4f|max-ms=%.4f|bad=%d\n"
                   egr--rounds nfiles (length lat-all)
                   (nth 0 st) (nth 1 st) (nth 2 st) (nth 3 st) egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
