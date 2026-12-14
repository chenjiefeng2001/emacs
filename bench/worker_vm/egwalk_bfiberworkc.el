;;; egwalk_bfiberworkc.el --- bfiber work: C scheduler -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md sections 183/205.  Work-bearing
;; bytecode fibers vs sequential: same rename workload
;; as section 140 (8 files, 20 hunks each, snapshot-
;; replace per hunk, yield per hunk).  Three paired
;; modes in one session: sequential, Elisp round-robin
;; via crdt--bfiber-resume (quantum 3, section 183),
;; and the C group scheduler crdt--bfiber-schedule
;; (quantum 3, cur-var bw--cur, section 191).  The C
;; mode asks how much of the Elisp loop's overhead
;; survives when scheduling itself is in C on a
;; work-bearing body.  Byte-identical branch texts
;; asserted in all modes; fibers freed at the end.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))
(defvar bw--states nil)
(defvar bw--cur 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun bw--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(let* ((nfiles egr--files)
       (bufs (make-vector nfiles nil))
       (bases (make-vector nfiles nil))
       (orig-texts (make-vector nfiles nil))
       (all-hunks nil)
       (expected nil))
  (dotimes (f nfiles)
    (let ((buf (get-buffer-create (format "bfiberwork-file-%d" f)))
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
      (push (bw--rename-hunks (aref orig-texts f)
                              "old_func_name" "new_func_name")
            all-hunks)))
  (setq all-hunks (nreverse all-hunks))
  (setq expected (mapcar (lambda (tx)
                           (replace-regexp-in-string
                            "old_func_name" "new_func_name" tx))
                         (append orig-texts nil)))
  (cl-labels
      ((fresh-branches ()
         (vconcat (mapcar #'buffer-snapshot-fork (append bases nil))))
       (check-branches (label branches)
         (dotimes (f nfiles)
           (egr--check (format "%s-branch-%d" label f)
                       (nth f expected)
                       (buffer-snapshot-text (aref branches f))))))
    ;; Sequential reference (same session pairing).
    (let ((branches (fresh-branches))
          (t0 (float-time)))
      (dotimes (f nfiles)
        (let ((snap (aref branches f)) (delta 0))
          (dolist (h (nth f all-hunks))
            (setq snap (buffer-snapshot-replace
                        snap (+ (aref h 0) delta) (+ (aref h 1) delta)
                        (aref h 2)))
            (setq delta (+ delta (length (aref h 2))
                           (- (aref h 0) (aref h 1)))))
          (aset branches f snap)))
      (check-branches "seq" branches)
      (princ (format "CRDT|bfiberwork-seq|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                     nfiles (length (car all-hunks))
                     (* 1000.0 (- (float-time) t0)) egr--bad)))
    ;; Bytecode fibers, quantum 3, Elisp resume loop.  One
    ;; shared compiled body; per-fiber state (branches, idx,
    ;; hunks) is read from bw--states at entry via bw--cur,
    ;; set by the scheduler before every resume.
    (let* ((branches (fresh-branches))
           (fibers (make-vector nfiles nil))
           (body (byte-compile
                  '(lambda ()
                     (let* ((st (aref bw--states bw--cur))
                            (br (aref st 0))
                            (idx (aref st 1))
                            (hunks (aref st 2))
                            (snap (aref br idx))
                            (delta 0))
                       (dolist (h hunks)
                         (setq snap (buffer-snapshot-replace
                                     snap (+ (aref h 0) delta)
                                     (+ (aref h 1) delta) (aref h 2)))
                         (setq delta (+ delta (length (aref h 2))
                                        (- (aref h 0) (aref h 1))))
                         (aset br idx snap)
                         (crdt--bfiber-yield idx))
                       'done))))
           (t0 (float-time)))
      (setq bw--states (make-vector nfiles nil))
      (dotimes (f nfiles)
        (aset bw--states f (vector branches f (nth f all-hunks)))
        (aset fibers f (crdt--bfiber-new body)))
      (let ((remaining nfiles))
        (while (> remaining 0)
          (dotimes (f nfiles)
            (unless (eq (aref fibers f) 'dead)
              (let ((done-round nil))
                (dotimes (_ 3)
                  (unless done-round
                    (setq bw--cur f)
                    (let ((r (crdt--bfiber-resume (aref fibers f))))
                      (when (eq (car r) 'done)
                        (setq done-round t
                              remaining (1- remaining))))))
                (when done-round (aset fibers f 'dead)))))))
      (check-branches "bfiber" branches)
      (princ (format "CRDT|bfiberwork|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                     nfiles (length (car all-hunks))
                     (* 1000.0 (- (float-time) t0)) egr--bad))
      (dotimes (f nfiles) (crdt--bfiber-free f)))
    ;; Bytecode fibers via C group scheduler (section 205).
    (let* ((branches (fresh-branches))
           (idx (make-vector nfiles nil))
           (body (byte-compile
                  '(lambda ()
                     (let* ((st (aref bw--states bw--cur))
                            (br (aref st 0))
                            (idx (aref st 1))
                            (hunks (aref st 2))
                            (snap (aref br idx))
                            (delta 0))
                       (dolist (h hunks)
                         (setq snap (buffer-snapshot-replace
                                     snap (+ (aref h 0) delta)
                                     (+ (aref h 1) delta) (aref h 2)))
                         (setq delta (+ delta (length (aref h 2))
                                        (- (aref h 0) (aref h 1))))
                         (aset br idx snap)
                         (crdt--bfiber-yield idx))
                       'done))))
           (t0 (float-time)))
      (setq bw--states (make-vector nfiles nil))
      (dotimes (f nfiles)
        (aset bw--states f (vector branches f (nth f all-hunks)))
        (aset idx f (crdt--bfiber-new body)))
      (crdt--bfiber-schedule idx 3 nil 'bw--cur)
      (check-branches "bfiberc" branches)
      (princ (format "CRDT|bfiberworkc|files=%d|hunks=%d|ms=%.3f|bad=%d\n"
                     nfiles (length (car all-hunks))
                     (* 1000.0 (- (float-time) t0)) egr--bad))
      (dotimes (f nfiles) (crdt--bfiber-free f))))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
