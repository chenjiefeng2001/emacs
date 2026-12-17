;;; egwalk_anchors.el --- bidirectional scene anchors  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 383 (section 85.1 prototype).
;; Extends the section 83 Display Scene with per-row
;; absolute byte offsets and provides the two-way
;; mapping between buffer byte offsets and scene
;; nodes (ROW . BYTE-COLUMNS), so Elisp primitives,
;; isearch and keyboard commands keep exact
;; correspondence with the plain text underneath a
;; rich scene:
;;
;;   byte->node  (buffer byte offset -> scene node)
;;   node->byte  (scene node -> buffer byte offset)
;;   node->char  (node -> buffer char position)
;;
;; Row R covers [START, START+LEN) of its text with
;; the newline at START+LEN; row == NROWS is the
;; end-of-buffer anchor.  Only character-boundary byte
;; offsets are valid inputs; mid-character offsets are
;; rejected (nil from byte->node).  Invariants checked
;; below: exact roundtrip at every boundary in both
;; directions, node roundtrips exactly at boundary
;; columns and nil roundtrips at mid-character ones,
;; monotonic ordering, frozen-scene stability across
;; live edits, multibyte rows, newline/end edges and
;; click-style node->char.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

;;;; Scene with byte offsets.

(cl-defstruct (anc-scene (:constructor anc-scene--make))
  text rows)   ; ROWS: vector of (START-BYTE LEN-BYTE TEXT), text sans newline

(defun anc-scene-build (text)
  "Build an anchor scene from frozen TEXT."
  (let ((rows nil) (start 0) (pos 0) (n (length text)))
    (while (< pos n)
      (let* ((eol (or (string-match "\n" text pos) n))
             (line (substring text pos eol))
             (len (string-bytes line)))
        (push (list start len line) rows)
        (setq start (+ start len 1)
              pos (1+ eol))))
    (anc-scene--make :text text :rows (vconcat (nreverse rows)))))

(defun anc--nrows (scene) (length (anc-scene-rows scene)))

(defun anc--end-byte (scene)
  "Total byte length of the scene text."
  (string-bytes (anc-scene-text scene)))

(defun anc--boundary-p (text byteoff)
  "True if BYTEOFF is a character boundary in TEXT."
  (let ((n (length text)) (b 0) (ok (and (= byteoff 0)
                                        (<= 0 (string-bytes text)))))
    (dotimes (i n)
      (setq b (+ b (string-bytes (substring text i (1+ i)))))
      (when (= b byteoff)
        (setq ok t)))
    ok))

(defun anc-byte-to-node (scene byteoff)
  "Map buffer BYTEOFF to scene node (ROW . COL), or nil.
Only character-boundary offsets of SCENE's text are valid.
End of text maps to (NROWS . 0)."
  (cond
   ((not (anc--boundary-p (anc-scene-text scene) byteoff)) nil)
   ((= byteoff (anc--end-byte scene))
    (cons (anc--nrows scene) 0))
   (t
    (let ((rows (anc-scene-rows scene)) (r 0) (res nil))
      (while (and (< r (length rows)) (not res))
        (let ((start (nth 0 (aref rows r)))
              (len (nth 1 (aref rows r))))
          ;; Row covers text [start, start+len]; the newline is
          ;; at start+len, inclusive for mapping purposes.
          (if (and (>= byteoff start)
                   (<= byteoff (+ start len)))
              (setq res (cons r (- byteoff start)))))
        (setq r (1+ r)))
      res))))

(defun anc-node-to-byte (scene node)
  "Map scene NODE (ROW . COL) back to a buffer byte offset."
  (let ((row (car node)) (col (cdr node)))
    (if (= row (anc--nrows scene))
        (anc--end-byte scene)
      (let* ((r (aref (anc-scene-rows scene) row))
             (start (nth 0 r)) (len (nth 1 r)))
        (unless (and (<= 0 col) (<= col len))
          (error "Column %d out of range for row %d" col row))
        (+ start col)))))

(defun anc-node-to-char (scene node)
  "Buffer character position for NODE (1-based, like point)."
  (byte-to-position (1+ (anc-node-to-byte scene node))))

(defun anc--node< (a b)
  (or (< (car a) (car b))
      (and (= (car a) (car b)) (< (cdr a) (cdr b)))))

;;;; Checks.

(defconst anc--text-mb
  (concat "first line ascii\n"
          "second " (string #xE9) " with " (string #x20AC) " euro\n"
          "third " (string #x4E2D) " wide\n"
          "last line"))

(dolist (text (list anc--text-mb
                    "plain ascii only\nsecond\n"
                    (concat (string #x301) "leading combining\nx")
                    "trailing newline\n"))
  (let* ((scene (anc-scene-build text))
         (n (string-bytes text))
         (prev nil))
    ;; Every boundary roundtrips and ordering is monotone.
    (dotimes (b (1+ n))
      (when (anc--boundary-p text b)
        (let* ((node (anc-byte-to-node scene b))
               (back (anc-node-to-byte scene node)))
          (egr--check (format "anchors-roundtrip-%d" b) b back)
          (when prev
            (egr--check (format "anchors-monotone-%d" b)
                        t (not (anc--node< node prev))))
          (setq prev node))))
    ;; Node roundtrip: identity at boundary columns, nil
    ;; otherwise (a node column is a byte column).
    (dotimes (r (1+ (anc--nrows scene)))
      (let* ((row (and (< r (anc--nrows scene)) (aref (anc-scene-rows scene) r)))
             (start (if row (nth 0 row) (anc--end-byte scene)))
             (len (if row (nth 1 row) 0)))
        (dotimes (col (1+ len))
          (let* ((node (cons r col))
                 (byte (anc-node-to-byte scene node))
                 (expected (cond ((not (anc--boundary-p text byte)) nil)
                                 ;; The end anchor is canonical: a row-end
                                 ;; column at end-of-text maps to (NROWS . 0).
                                 ((= byte (anc--end-byte scene))
                                  (cons (anc--nrows scene) 0))
                                 (t node))))
            (egr--check (format "anchors-node-%d-%d" r col)
                        expected (anc-byte-to-node scene byte))))))))

;; Frozen scene is stable across live edits (the anchor
;; contract for remote clients holding only a scene).
(with-temp-buffer
  (insert anc--text-mb)
  (let* ((text (buffer-substring-no-properties (point-min) (point-max)))
         (scene (anc-scene-build text))
         (node (cons 1 0))
         (byte (anc-node-to-byte scene node)))
    (goto-char (point-min))
    (insert "INSERTED PREFIX ")
    (delete-region 20 24)
    (egr--check "anchors-frozen-node" node (anc-byte-to-node scene byte))
    (egr--check "anchors-frozen-byte" byte (anc-node-to-byte scene node))
    (egr--check "anchors-frozen-text" text (anc-scene-text scene))))

;; Click-style hit test: a scene node maps to a buffer char
;; position holding exactly the character the frozen row
;; shows at that column.
(with-temp-buffer
  (insert anc--text-mb)
  (let* ((text (buffer-substring-no-properties (point-min) (point-max)))
         (scene (anc-scene-build text))
         (row2 (aref (anc-scene-rows scene) 2))
         (charidx 6)                   ; 'w' in "third 中 wide"? see below
         (col (string-bytes (substring (nth 2 row2) 0 charidx)))
         (node (cons 2 col))
         (pos (anc-node-to-char scene node)))
    (egr--check "anchors-hit-col" col (cdr node))
    (egr--check "anchors-hit-char"
                (aref (nth 2 row2) charidx)
                (char-after pos))))

;; Row count matches line count (section 83 scene shape).
(with-temp-buffer
  (insert anc--text-mb)
  (let ((scene (anc-scene-build (buffer-substring-no-properties
                                 (point-min) (point-max)))))
    (egr--check "anchors-rows" 4 (anc--nrows scene))
    (egr--check "anchors-end-node" (cons 4 0)
                (anc-byte-to-node scene (anc--end-byte scene)))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
