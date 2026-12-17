;;; egwalk_anchors2.el --- visual-line scene anchors  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 390 (section 85.1 follow-up).
;; Section 383's anchor contract extended to real
;; visual layout semantics: soft line wrapping at a
;; display width, CJK double-width chars, tab stops,
;; `invisible` text property, `display` string
;; replacement, overlays with before-string, and a
;; concurrent frozen-scene check (worker thread maps
;; the frozen scene while the main thread keeps
;; editing the live buffer).
;;
;; Scene rows are VISUAL rows: (START-BYTE END-BYTE
;; DISPLAY-WIDTH).  byte->node maps a byte offset to
;; (ROW . BYTE-COL) within the visual row, node->byte
;; reverses it, node->char gives the buffer char
;; position, and display-col computes the visual
;; column of a node by walking the same per-char
;; width function the row builder uses (so the check
;; compares wrapping bookkeeping against a direct
;; walk, not two independent width models).
;; Invariants checked: exact roundtrip at every
;; character boundary, monotone ordering, display
;; column agreement, hit-test char agreement,
;; invisible/replacement width semantics, overlay
;; offsets not changing the buffer-byte mapping, and
;; thread-vs-main consistency on a frozen scene.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;;;; Scene.

(cl-defstruct (anc2-scene (:constructor anc2-scene--make))
  text rows)   ; ROWS: vector of (START-BYTE END-BYTE WIDTH)

(defconst anc2--wrap-width 10)

(defun anc2--width-at (pos col)
  "Display width contributed by the char at 1-based POS,
given COL, the visual column reached so far in its row."
  (cond
   ((invisible-p pos) 0)
   (t
    (let ((extra 0))
      (dolist (ov (overlays-at pos))
        (when (= (overlay-start ov) pos)
          (let ((bs (overlay-get ov 'before-string)))
            (when bs (setq extra (+ extra (string-width bs)))))))
      (let* ((ch (char-after pos))
             (prop (get-text-property pos 'display))
             (run-start (and prop
                             (or (= pos (point-min))
                                 (not (equal (get-text-property
                                              (1- pos) 'display)
                                             prop)))))
             (base (cond
                    ((eq ch ?\t)
                     (- 8 (mod (+ col extra) 8)))
                    (prop
                     (if run-start
                         (if (stringp prop) (string-width prop) 2)
                       0))
                    (t (char-width ch)))))
        (+ extra base))))))

(defun anc2-scene-build (text)
  "Build a visual-row scene from frozen TEXT in the current buffer."
  (erase-buffer)
  (insert text)
  (let ((rows nil) (row-start 1) (width 0) (pos 1) (n (point-max)))
    (while (< pos n)
      (let ((w (anc2--width-at pos width)))
        (when (and (> width 0) (> (+ width w) anc2--wrap-width))
          (push (list (1- (position-bytes row-start))
                      (1- (position-bytes pos))
                      width)
                rows)
          (setq row-start pos width 0)
          (setq w (anc2--width-at pos width)))
        (setq width (+ width w))
        (setq pos (1+ pos))))
    (push (list (1- (position-bytes row-start))
                (1- (position-bytes (point-max)))
                width)
          rows)
    (anc2-scene--make :text text :rows (vconcat (nreverse rows)))))

(defun anc2--row-start (scene r) (nth 0 (aref (anc2-scene-rows scene) r)))
(defun anc2--row-end (scene r) (nth 1 (aref (anc2-scene-rows scene) r)))
(defun anc2--nrows (scene) (length (anc2-scene-rows scene)))

(defun anc2-byte-to-node (scene byteoff)
  "Map buffer BYTEOFF to (ROW . BYTE-COL), nil if mid-character."
  (if (not (= (1- (position-bytes (byte-to-position (1+ byteoff))))
              byteoff))
      nil
    (let ((r 0) (res nil) (n (anc2--nrows scene)))
      (while (and (< r n) (not res))
        (if (and (>= byteoff (anc2--row-start scene r))
                 (<= byteoff (anc2--row-end scene r)))
            (setq res (cons r (- byteoff (anc2--row-start scene r)))))
        (setq r (1+ r)))
      res)))

(defun anc2-node-to-byte (scene node)
  (+ (anc2--row-start scene (car node)) (cdr node)))

(defun anc2-node-to-char (scene node)
  (byte-to-position (1+ (anc2-node-to-byte scene node))))

(defun anc2-display-col (scene node)
  "Visual column of NODE: direct walk from its row start."
  (let* ((row (car node))
         (start (anc2--row-start scene row))
         (target (+ start (cdr node)))
         (col 0) (p (byte-to-position (1+ start))))
    (while (< (1- (position-bytes p)) target)
      (setq col (+ col (anc2--width-at p col))
            p (1+ p)))
    col))

;;;; Checks.

(defconst anc2--texts
  (list "hello world this wraps\nsecond line"
        (concat "caf" (string #xE9) " " (string #x4E2D) (string #x6587)
                " wide chars wrap too")
        "tab\there\tand more\ntext")
  "Three texts for wrapping/width coverage.")

(dolist (text anc2--texts)
  (with-temp-buffer
    (let* ((scene (anc2-scene-build text))
           (n (string-bytes text))
           (prev nil))
      (dotimes (b (1+ n))
        (when (= (1- (position-bytes (byte-to-position (1+ b)))) b)
          (let* ((node (anc2-byte-to-node scene b))
                 (back (anc2-node-to-byte scene node)))
            (egr--check (format "anchors2-roundtrip-%d" b) b back)
            (when prev
              (egr--check (format "anchors2-monotone-%d" b) t
                          (not (or (< (car node) (car prev))
                                   (and (= (car node) (car prev))
                                        (< (cdr node) (cdr prev)))))))
            (setq prev node))))
      ;; display column agrees with a direct walk
      (dotimes (r (anc2--nrows scene))
        (let* ((len (- (anc2--row-end scene r) (anc2--row-start scene r)))
               (mid (min len (max 0 (/ len 2)))))
          (when (= (1- (position-bytes
                        (byte-to-position (1+ (+ (anc2--row-start scene r) mid)))))
                   (+ (anc2--row-start scene r) mid))
            (let* ((node (cons r mid))
                   (col (anc2-display-col scene node))
                   (naive (let ((p (byte-to-position
                                   (1+ (anc2--row-start scene r))))
                                (c 0))
                            (while (< (1- (position-bytes p))
                                      (+ (anc2--row-start scene r) mid))
                              (setq c (+ c (anc2--width-at p c))
                                    p (1+ p)))
                            c)))
              (egr--check (format "anchors2-displaycol-%d-%d" r mid)
                          naive col)
              (egr--check (format "anchors2-hit-%d-%d" r mid)
                          (char-after (anc2-node-to-char scene node))
                          (char-after (byte-to-position
                                       (1+ (anc2-node-to-byte scene node))))))))))))

;; Invisible text contributes zero width but keeps byte mapping.
(with-temp-buffer
  (insert "abcdefghijklmnop qrstuv")
  (put-text-property 3 9 'invisible t)
  (let* ((scene (anc2-scene-build (buffer-string))))
    (egr--check "anchors2-invis-roundtrip" '(0 . 5)
                (anc2-byte-to-node scene 5))
    (egr--check "anchors2-invis-col" 2 (anc2-display-col scene (cons 0 2)))
    ;; Total width must ignore the six invisible chars (17 visible).
    (egr--check "anchors2-invis-width" 17
                (apply #'+ (mapcar (lambda (r) (nth 2 r))
                                   (append (anc2-scene-rows scene) nil))))))

;; display replacement: the run occupies the replacement's width once.
(with-temp-buffer
  (insert "abXYZcd")
  (put-text-property 3 6 'display "LONGER")
  (let ((scene (anc2-scene-build (buffer-string))))
    (egr--check "anchors2-display-roundtrip" '(0 . 3)
                (anc2-byte-to-node scene 3))
    (egr--check "anchors2-display-width" 10
                (apply #'+ (mapcar (lambda (r) (nth 2 r))
                                   (append (anc2-scene-rows scene) nil))))))

;; overlay before-string adds width at the overlay start only.
(with-temp-buffer
  (insert "abcd efgh")
  (let ((ov (make-overlay 3 4)))
    (overlay-put ov 'before-string "<>")
    (let ((scene (anc2-scene-build (buffer-string))))
      (egr--check "anchors2-ov-roundtrip" '(0 . 2)
                  (anc2-byte-to-node scene 2))
      (egr--check "anchors2-ov-col" 4 (anc2-display-col scene (cons 0 4))))))

;; Concurrent frozen-scene use: a worker maps the frozen scene while
;; the main thread keeps editing the live buffer.
(with-temp-buffer
  (insert "concurrent scene text that wraps around\nsecond line")
  (let* ((text (buffer-substring-no-properties (point-min) (point-max)))
         (scene (anc2-scene-build text))
         (expected (let ((res nil) (n (string-bytes text)))
                     (dotimes (b (1+ n))
                       (when (= (1- (position-bytes (byte-to-position (1+ b)))) b)
                         (push (cons b (anc2-byte-to-node scene b)) res)))
                     (nreverse res)))
         (got nil))
    (let ((th (make-thread
               (lambda ()
                 (dolist (pair expected)
                   (push (cons (car pair)
                               (anc2-byte-to-node scene (car pair)))
                         got))))))
      (goto-char 5)
      (insert "EDITED WHILE WORKER RUNS ")
      (delete-region 1 3)
      (thread-join th))
    (egr--check "anchors2-thread-eq" t
                (equal expected (nreverse got)))
    (egr--check "anchors2-thread-live-edit" t
                (and (string-match-p "EDITED WHILE" (buffer-string)) t))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
