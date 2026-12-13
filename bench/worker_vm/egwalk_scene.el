;;; egwalk_scene.el --- frozen-frame scene layout decoupling  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 83.  Frame capture = immutable tuple
;; (forked snapshot root, text+properties, window-start and
;; point offsets); a Display Scene (per-row text + face spans
;; + cursor geometry) is built purely from the frozen tuple.
;; Checks: capture costs (bare fork vs full tuple), isolation
;; (live-buffer mutation after capture cannot leak into the
;; scene), sequential vs threaded per-window build (scenes
;; equal; wall times printed, no speedup assumed), and a
;; row-level scene diff after a one-line live edit.
;; No GPU/display backend exists in this environment (build
;; is --without-x): the render thread itself is NOT
;; prototyped; the scene is the decoupler's contract.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "4")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "600")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun scene--capture (buf snap)
  "Frozen frame tuple for BUF: (FORK TEXT+PROPS . (WINSTART POINT))."
  (with-current-buffer buf
    (list (buffer-snapshot-fork snap)
          (buffer-substring (point-min) (point-max))
          (cons (1- (window-start)) (1- (point))))))

(defun scene--row-of-offset (text offset)
  "Row index containing char OFFSET in TEXT (offset may be at end)."
  (let ((row 0) (pos 0))
    (while (and (string-match "\n" text pos) (<= (match-end 0) offset))
      (setq row (1+ row) pos (match-end 0)))
    row))

(defun scene--build (tuple)
  "Build a Display Scene purely from frozen TUPLE.
Rows: (TEXT SPANS) with SPANS (START LEN FACE) coalesced runs.
Cursor: (ROW . COL).  Window-start row included."
  (let* ((text (nth 1 tuple))
         (winstart (car (nth 2 tuple)))
         (point (cdr (nth 2 tuple)))
         (rows nil) (pos 0) (n (length text)))
    (while (< pos n)
      (let* ((eol (or (string-match "\n" text pos) n))
             (line (substring text pos eol))
             (spans nil) (p pos))
        (while (< p eol)
          (let* ((face (get-text-property p 'face text))
                 (next (min eol (next-single-char-property-change
                                 p 'face text eol))))
            (push (vector (- p pos) (- next p) face) spans)
            (setq p next)))
        (push (cons line (nreverse spans)) rows)
        (setq pos (1+ eol))))
    (setq rows (nreverse rows))
    (let* ((crow (scene--row-of-offset text point))
           (rstart (save-match-data
                     (let ((p 0) (r 0))
                       (while (< r crow)
                         (string-match "\n" text p)
                         (setq p (match-end 0) r (1+ r)))
                       p))))
      (list rows
            (cons crow (- point rstart))
            (scene--row-of-offset text winstart)))))

(defun scene--row-diff (a b)
  "Rows differing between scenes by common prefix/suffix trim."
  (let* ((ra (nth 0 a)) (rb (nth 0 b))
         (va (vconcat ra)) (vb (vconcat rb))
         (na (length va)) (nb (length vb))
         (lo 0))
    (while (and (< lo na) (< lo nb) (equal (aref va lo) (aref vb lo)))
      (setq lo (1+ lo)))
    (let ((ha na) (hb nb))
      (while (and (> ha lo) (> hb lo)
                  (equal (aref va (1- ha)) (aref vb (1- hb))))
        (setq ha (1- ha) hb (1- hb)))
      (+ (- ha lo) (- hb lo)))))

(defun scene--timing ()
  (let* ((nfiles egr--files)
         (bufs (make-vector nfiles nil))
         (snaps (make-vector nfiles nil))
         (tuples (make-vector nfiles nil))
         (seq-scenes (make-vector nfiles nil)))
    (dotimes (f nfiles)
      (let ((buf (get-buffer-create (format "scene-file-%d" f))))
        (with-current-buffer buf
          (erase-buffer)
          (dotimes (i egr--lines)
            (insert (if (zerop (mod i 10))
                        (concat (propertize "static" 'face 'scene-kw)
                                (format " int f%d_%d(void) { return %d; }\n" f i i))
                      (format "/* file %d line %d */\n" f i))))
          (goto-char (point-min))
          (forward-line 5)
          (set-window-buffer (selected-window) buf)
          (set-window-start (selected-window) (point))
          (goto-char (point-min))
          (forward-line 7))
        (aset bufs f buf)
        (aset snaps f (buffer-snapshot buf))))
    ;; Capture costs: bare fork vs full tuple.
    (let* ((reps 1000) (t0 (float-time)))
      (dotimes (_ reps) (buffer-snapshot-fork (aref snaps 0)))
      (princ (format "CRDT|scene-capture|fork-us=%.3f\n"
                     (/ (* 1e6 (- (float-time) t0)) reps))))
    (let ((t0 (float-time)))
      (dotimes (_ 20)
        (dotimes (f nfiles)
          (aset tuples f (scene--capture (aref bufs f) (aref snaps f)))))
      (princ (format "CRDT|scene-capture|tuple-ms-per-frame=%.3f\n"
                     (/ (* 1000.0 (- (float-time) t0)) 20))))
    ;; Sequential vs threaded scene builds.
    (let ((t0 (float-time)))
      (dotimes (f nfiles)
        (aset seq-scenes f (scene--build (aref tuples f))))
      (let ((seq-ms (* 1000.0 (- (float-time) t0))))
        (let* ((threads (make-vector nfiles nil))
               (thr-scenes (make-vector nfiles nil))
               (tt0 (float-time)))
          (dotimes (f nfiles)
            (let ((tuple (aref tuples f)) (idx f))
              (aset threads f
                    (make-thread
                     (lambda () (aset thr-scenes idx
                                       (scene--build tuple)))))))
          (dotimes (f nfiles) (thread-join (aref threads f)))
          (let ((thr-ms (* 1000.0 (- (float-time) tt0))))
            (dotimes (f nfiles)
              (egr--check (format "scene-thread-eq-%d" f)
                          (aref seq-scenes f) (aref thr-scenes f)))
            (princ (format "CRDT|scene-build|files=%d|rows=%d|seq-ms=%.2f|thread-ms=%.2f|bad=%d\n"
                           nfiles (length (nth 0 (aref seq-scenes 0)))
                           seq-ms thr-ms egr--bad))))))
    ;; Row diff after a one-line live insertion in file 1.
    (when (> nfiles 1)
      (with-current-buffer (aref bufs 1)
        (let ((buffer-undo-list t))
          (goto-char (point-min))
          (forward-line 10)
          (insert "/* inserted line */\n")))
      (let* ((tuple1b (scene--capture (aref bufs 1) (aref snaps 1)))
             (scene1b (scene--build tuple1b)))
        (princ (format "CRDT|scene-diff|changed-rows=%d\n"
                       (scene--row-diff (aref seq-scenes 1) scene1b)))
        (egr--check "scene-diff-positive" t
                    (> (scene--row-diff (aref seq-scenes 1) scene1b) 0))))
    ;; Isolation: mutation after capture cannot leak into scene.
    (when (> nfiles 2)
      (let* ((tuple (scene--capture (aref bufs 2) (aref snaps 2)))
             (s1 (scene--build tuple)))
        (with-current-buffer (aref bufs 2)
          (let ((buffer-undo-list t))
            (goto-char (point-min))
            (insert "/* mutation */\n")))
        (egr--check "scene-isolation" s1 (scene--build tuple))
        (egr--check "scene-live-differs" t
                    (not (equal s1 (scene--build
                                    (scene--capture (aref bufs 2)
                                                    (aref snaps 2))))))))
    (princ (format "CRDT|done|files=%d|bad=%d\n" nfiles egr--bad))))

(scene--timing)
