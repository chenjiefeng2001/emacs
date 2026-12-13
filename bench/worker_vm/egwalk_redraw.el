;;; egwalk_redraw.el --- snapshot publishing + redraw throttle  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 81.  Rope-snapshot-as-authoritative
;; store prototype: a sequential effect stream (single-author
;; insert/delete records, each effect one hunk in evolving
;; coordinates) is folded into a snapshot lineage via
;; `buffer-snapshot-replace' (the section 69 primitive).
;; A live buffer is then driven by three publish policies:
;;   A per-effect        -- apply + point-restore every effect
;;   B throttled-sequential -- apply every effect raw, restore/
;;                             check only at 16ms-style checkpoints
;;   C throttled-materialize -- at checkpoints, replace live
;;                             text by snapshot-text wholesale;
;;                             cursor repositioned from tracked
;;                             map state (markers cannot ride)
;; Publish-boundary texts and cursor offsets are checked at
;; every checkpoint against the generation-side model.
;; This is a bench prototype of the publishing path, NOT a
;; replacement of gap-buffer storage (see WORKER_VM.md 81).

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "600")))
(defvar egr--effects (string-to-number (or (getenv "CRDT_EFFECTS") "4000")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun egr--rand (state n)
  (setcar state (mod (+ (* (car state) 1103515245) 12345) 2147483648))
  (mod (car state) n))

(defun redraw--map-pos (pos hunks)
  "Map 0-based POS through HUNKS [BEG END REPL] in old coords.
Nil-insertion semantics (section 79): at/before start
unchanged; strictly after end shifts by length delta;
inside or exactly at end clamps to start."
  (let ((p pos) (delta 0))
    (dolist (h hunks)
      (let* ((beg (+ (aref h 0) delta))
             (end (+ (aref h 1) delta))
             (len (length (aref h 2))))
        (cond
         ((<= p beg) nil)
         ((> p end) (setq p (+ p len (- beg end))))
         (t (setq p beg)))
        (setq delta (+ delta len (- beg end)))))
    p))

(defun redraw--offset-of (items idx)
  "Char offset of record IDX (0-based) in ITEMS."
  (let ((off 0) (rest items))
    (dotimes (_ idx off)
      (setq off (+ off (length (car rest))))
      (setq rest (cdr rest)))))

(defun redraw--timing ()
  (let ((texts nil))
    (dotimes (i egr--lines)
      (push (format "static int function_%03d(int a, int b) { return a * %d + b; } /* line %d */\n"
                    i (1+ i) i)
            texts))
    (setq texts (nreverse texts))
    (let* ((base-buffer (get-buffer-create "redraw-base"))
           (base-snap nil)
           (rng (list 987654321))
           (items (copy-sequence texts))
           (total-chars (apply #'+ (mapcar #'length texts)))
           (exp-cursor (/ total-chars 2))
           (init-cursor exp-cursor)
           (effects nil)
           (checkpoints nil)         ; (ITEMS-COPY . EXP-CURSOR) per checkpoint
           (checkpoint-every (max 1 (/ egr--effects 8)))
           (gen-t0 (float-time))
           (gen-elapsed nil))
      (with-current-buffer base-buffer
        (erase-buffer)
        (dolist (tx texts) (insert tx)))
      (setq base-snap (buffer-snapshot base-buffer))
      (kill-buffer base-buffer)
      ;; Generation: sequential single-author effect stream.
      (dotimes (i egr--effects)
        (let* ((n (length items))
               (del-p (and (> n 0) (>= (egr--rand rng 100) 80))))
          (if del-p
              (let* ((idx (egr--rand rng n))
                     (off (redraw--offset-of items idx))
                     (victim (nth idx items))
                     (hunk (vector off (+ off (length victim)) "")))
                (push hunk effects)
                (setq exp-cursor (redraw--map-pos exp-cursor (list hunk)))
                (setq items (append (seq-take items idx)
                                    (seq-drop items (1+ idx)))))
            (let* ((idx (egr--rand rng (1+ n)))
                   (off (redraw--offset-of items idx))
                   (text (format "R-ins-%d\n" i))
                   (hunk (vector off off text)))
              (push hunk effects)
              (setq exp-cursor (redraw--map-pos exp-cursor (list hunk)))
              (setq items (append (seq-take items idx)
                                  (list text)
                                  (seq-drop items idx))))))
        (when (zerop (mod (1+ i) checkpoint-every))
          (push (cons (copy-sequence items) exp-cursor) checkpoints)))
      (setq gen-elapsed (* 1000.0 (- (float-time) gen-t0)))
      (setq effects (nreverse effects)
            checkpoints (nreverse checkpoints))
      (egr--check "gen-effect-count" egr--effects (length effects))
      (egr--check "gen-checkpoints" 8 (length checkpoints))
      ;; Snapshot phase: fold every effect into the lineage.
      (let* ((snap base-snap) (idx 0) (snap-checks nil)
             (t0 (float-time)) (snap-ms nil))
        (dolist (h effects)
          (setq snap (buffer-snapshot-replace snap (aref h 0) (aref h 1)
                                              (aref h 2)))
          (setq idx (1+ idx))
          (when (zerop (mod idx checkpoint-every))
            (push snap snap-checks)))
        (setq snap-ms (* 1000.0 (- (float-time) t0))
              snap-checks (nreverse snap-checks))
        (egr--check "snap-final" (apply #'concat items)
                    (buffer-snapshot-text snap))
        (cl-loop for sn in snap-checks
                 for cp in checkpoints
                 do (egr--check "snap-checkpoint"
                                (apply #'concat (car cp))
                                (buffer-snapshot-text sn)))
        (princ (format "CRDT|redraw-gen|effects=%d|gen-ms=%.2f|snap-ms=%.2f|checkpoints=%d|bad=%d\n"
                       egr--effects gen-elapsed snap-ms
                       (length checkpoints) egr--bad))
        ;; Policy helper: fresh live buffer + cursor/win markers.
        (cl-labels
            ((fresh-live (name)
               (let ((b (get-buffer-create name)))
                 (with-current-buffer b
                   (erase-buffer)
                   (dolist (tx texts) (insert tx)))
                 b))
             (check-point (buf cursor cp label)
               (egr--check (format "redraw-%s-text" label)
                           (apply #'concat (car cp))
                           (with-current-buffer buf (buffer-string)))
               (egr--check (format "redraw-%s-cursor" label)
                           (cdr cp)
                           (with-current-buffer buf
                             (1- (marker-position cursor)))))
             (apply-raw (buf h)
               (with-current-buffer buf
                 (let ((buffer-undo-list t))
                   (delete-region (1+ (aref h 0)) (1+ (aref h 1)))
                   (goto-char (1+ (aref h 0)))
                   (insert (aref h 2)))))
             (run-policy (label mode)
               (let* ((buf (fresh-live (format "redraw-%s" label)))
                      (cursor (with-current-buffer buf
                                (copy-marker (1+ init-cursor) nil)))
                      (idx 0) (publishes 0) (edits 0)
                      (t0 (float-time)))
                 (with-current-buffer buf
                   (set-window-buffer (selected-window) buf))
                 (dolist (h effects)
                   (setq idx (1+ idx))
                   (pcase mode
                     ('A (apply-raw buf h)
                        (setq edits (1+ edits) publishes (1+ publishes))
                        (with-current-buffer buf
                          (goto-char (marker-position cursor))))
                     ('B (apply-raw buf h)
                        (setq edits (1+ edits)))
                     ('C nil))
                   (when (zerop (mod idx checkpoint-every))
                     (let ((cp (nth (1- (/ idx checkpoint-every))
                                    checkpoints))
                           (sn (nth (1- (/ idx checkpoint-every))
                                    snap-checks)))
                       (pcase mode
                         ('B (setq publishes (1+ publishes))
                            (with-current-buffer buf
                              (goto-char (marker-position cursor))))
                         ('C (setq publishes (1+ publishes)
                                   edits (1+ edits))
                            (with-current-buffer buf
                              (erase-buffer)
                              (insert (buffer-snapshot-text sn))
                              (goto-char (1+ (cdr cp)))
                              ;; Markers cannot ride materialization;
                              ;; re-anchor from tracked map state.
                              (set-marker cursor (1+ (cdr cp))))))
                       (check-point buf cursor cp label))))
                 (let ((elapsed (* 1000.0 (- (float-time) t0))))
                   (egr--check (format "redraw-%s-final" label)
                               (apply #'concat items)
                               (with-current-buffer buf (buffer-string)))
                   (princ (format "CRDT|redraw|policy=%s|publishes=%d|edits=%d|apply-ms=%.2f|bad=%d\n"
                                  label publishes edits elapsed egr--bad))
                   (kill-buffer buf)))))
          (run-policy "A" 'A)
          (run-policy "B" 'B)
          (run-policy "C" 'C))
        (princ (format "CRDT|done|effects=%d|bad=%d\n"
                       egr--effects egr--bad))))))

(redraw--timing)
