;;; egwalk_ttreplay.el --- deterministic edit recording and replay -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 386 (section 86.1 prototype).
;; A lightweight recording ring over a buffer's edits:
;; before/after-change hooks capture each change as
;; (BEG OLD-TEXT NEW-TEXT) plus the full text state
;; after it; the session exports as a small Lisp
;; package [FORMAT INITIAL-TEXT RECORDS...].  The
;; package replays forward into a fresh buffer
;; (asserting OLD matches at every step - determinism
;; check) or steps backward from the end, retracing
;; the recorded states exactly.  This is the Elisp
;; prototype of the replay idea; the C version
;; would keep rope roots from the immutable version
;; chain instead of text copies (section 86.1).
;;
;; Checks: forward replay equals the recorded final
;; text; backward K steps equal the recorded state
;; after edit N-K; package print/read roundtrip;
;; a tampered package is rejected; multibyte,
;; deletion and replacement edits are covered.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;;;; Recorder.

(defvar ttr--on nil)
(defvar ttr--pending nil)   ; stack of (BEG END OLD-TEXT)
(defvar ttr--rec nil)       ; newest-first (BEG OLD NEW)
;; Section 391: full-text states are verification-only (the
;; package never contains them); the recorder itself is
;; O(changed bytes).
(defvar ttr--capture-states nil)
(defvar ttr--states nil)    ; newest-first full texts (states[0] = final)
(defvar ttr--initial nil)

(defun ttr--before (beg end)
  (when ttr--on
    (push (list beg end (buffer-substring-no-properties beg end))
          ttr--pending)))

(defun ttr--after (beg end oldlen)
  (when ttr--on
    (let* ((p (pop ttr--pending))
           (obeg (nth 0 p)) (oend (nth 1 p)) (old (nth 2 p))
           (new (buffer-substring-no-properties beg end)))
      (unless (and (= obeg beg) (= oend (+ beg oldlen)))
        (error "ttr: mismatched change pair"))
      (push (vector beg old new) ttr--rec)
      (when ttr--capture-states
        (push (buffer-substring-no-properties (point-min) (point-max))
              ttr--states)))))

(defun ttr--start ()
  (setq ttr--initial (buffer-substring-no-properties (point-min) (point-max))
        ttr--rec nil ttr--states nil ttr--pending nil ttr--on t)
  (add-hook 'before-change-functions #'ttr--before nil t)
  (add-hook 'after-change-functions #'ttr--after nil t))

(defun ttr--stop ()
  (setq ttr--on nil)
  (remove-hook 'before-change-functions #'ttr--before t)
  (remove-hook 'after-change-functions #'ttr--after t))

(defun ttr--package ()
  (vector 1 ttr--initial (vconcat (reverse ttr--rec))))

;;;; Replay.

(defun ttr--nsteps (pkg) (length (aref pkg 2)))

(defun ttr--to-final (pkg)
  "Apply all records forward; assert OLD at each step."
  (with-temp-buffer
    (insert (aref pkg 1))
    (let ((recs (aref pkg 2)))
      (dotimes (i (length recs))
        (let* ((r (aref recs i))
               (beg (aref r 0)) (old (aref r 1)) (new (aref r 2)))
          (unless (equal (buffer-substring-no-properties
                          beg (+ beg (length old)))
                         old)
            (error "ttr: replay mismatch at record %d" i))
          (goto-char beg)
          (delete-region beg (+ beg (length old)))
          (insert new))))
    (buffer-substring-no-properties (point-min) (point-max))))

(defun ttr--back (pkg steps)
  "Rebuild final, then apply the last STEPS records in reverse."
  (with-temp-buffer
    (insert (ttr--to-final pkg))
    (let ((recs (aref pkg 2)) (n (ttr--nsteps pkg)))
      (dotimes (_ steps)
        (setq n (1- n))
        (let* ((r (aref recs n))
               (beg (aref r 0)) (old (aref r 1)) (new (aref r 2)))
          (unless (equal (buffer-substring-no-properties
                          beg (+ beg (length new)))
                         new)
            (error "ttr: back mismatch at record %d" n))
          (goto-char beg)
          (delete-region beg (+ beg (length new)))
          (insert old))))
    (buffer-substring-no-properties (point-min) (point-max))))

;;;; Scripted session.

(with-temp-buffer
  (insert "start line\n")
  (setq ttr--capture-states t)
  (ttr--start)
  (goto-char (point-max))
  (insert "alpha ")
  (insert (string #xE9 #x20AC) " ")
  (goto-char 3)
  (delete-region 3 7)
  (insert "REPLACED")
  (goto-char (point-max))
  (insert "tail")
  (goto-char 2)
  (insert "x")
  (ttr--stop)

  (let* ((pkg (ttr--package))
         (final (car ttr--states))
         (n (ttr--nsteps pkg))
         (back-ok t))

    ;; Protocol shape: format, initial text, N records.
    (egr--check "ttreplay-format" 1 (aref pkg 0))
    (egr--check "ttreplay-initial" "start line\n" (aref pkg 1))
    (egr--check "ttreplay-nrecords" (length ttr--rec) n)
    (egr--check "ttreplay-nonempty" t (> n 3))

    ;; Forward replay reproduces the final text exactly.
    (egr--check "ttreplay-forward" final (ttr--to-final pkg))

    ;; Backward retrace: step K equals the state recorded K edits
    ;; before the end (states[K]; K=n is the initial text, checked
    ;; separately below).
    (dotimes (k n)
      (unless (equal (nth k ttr--states) (ttr--back pkg k))
        (setq back-ok nil)))
    (egr--check "ttreplay-backward-chain" t back-ok)
    (egr--check "ttreplay-back-to-initial" (aref pkg 1) (ttr--back pkg n))

    ;; Package survives printing/reading.
    (let ((pkg2 (read (prin1-to-string pkg))))
      (egr--check "ttreplay-roundtrip" final (ttr--to-final pkg2)))

    ;; A tampered record is rejected (determinism check fires).
    (let ((pkg3 (read (prin1-to-string pkg))))
      (aset (aref (aref pkg3 2) 0) 1 "TAMPERED")
      (egr--check "ttreplay-tamper-rejected" t
                  (condition-case nil
                      (progn (ttr--to-final pkg3) nil)
                    (error t))))))

;; Section 391: package memory is O(changed bytes), not
;; O(edits x text).  A 300-edit session over a 2000-char
;; buffer: printed package size vs the naive per-edit
;; full-state total.
(with-temp-buffer
  (insert (make-string 2000 ?x))
  (setq ttr--capture-states nil)
  (ttr--start)
  (let ((seed 12345))
    (dotimes (_ 300)
      (setq seed (mod (+ (* seed 1103515245) 12345) 2147483648))
      (let* ((len (buffer-size))
             (pos (1+ (mod (ash seed -8) len))))
        (goto-char pos)
        (pcase (mod seed 3)
          (0 (insert "AB"))
          (1 (delete-char (min 3 (- (point-max) pos))))
          (_ (insert (string (+ ?a (mod seed 26)))))))))
  (ttr--stop)
  (let* ((pkg (ttr--package))
         (final (buffer-substring-no-properties (point-min) (point-max)))
         (pkg-bytes (string-bytes (prin1-to-string pkg)))
         (naive-bytes (with-temp-buffer
                        (insert (aref pkg 1))
                        (let ((sum 0))
                          (dotimes (i (ttr--nsteps pkg))
                            (let* ((r (aref (aref pkg 2) i))
                                   (beg (aref r 0))
                                   (old (aref r 1))
                                   (new (aref r 2)))
                              (goto-char beg)
                              (delete-region beg (+ beg (length old)))
                              (insert new)
                              (setq sum (+ sum (buffer-size)))))
                          sum))))
    (egr--check "ttreplay-mem-forward" final (ttr--to-final pkg))
    (egr--check "ttreplay-mem-ratio" t (< pkg-bytes (/ naive-bytes 10)))
    (princ (format "CRDT|ttreplay|pkg-bytes=%d|naive-bytes=%d\n"
                   pkg-bytes naive-bytes))))

;; Section 391: edits made from a worker thread are recorded
;; (hooks run under the global lock) and replay exactly.
(with-temp-buffer
  (insert "threaded base text\n")
  (ttr--start)
  (let ((th (make-thread
             (lambda ()
               (dotimes (i 40)
                 (goto-char (point-max))
                 (insert (format "t%d " i))
                 (when (> (point-max) 60)
                   (goto-char 1)
                   (delete-char 2)))))))
    (thread-join th))
  (ttr--stop)
  (let* ((pkg (ttr--package))
         (final (buffer-substring-no-properties (point-min) (point-max))))
    (egr--check "ttreplay-thread-forward" final (ttr--to-final pkg))
    (egr--check "ttreplay-thread-nonempty" t (> (ttr--nsteps pkg) 20))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
