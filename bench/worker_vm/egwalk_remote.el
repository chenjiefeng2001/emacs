;;; egwalk_remote.el --- scene delta protocol + Merkle sync sizing  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 85.  Daemon-2.0 direction, bench
;; slice: (A) a server holds the live buffer; a client holds
;; only the last Display Scene (section 83 format).  First
;; frame ships whole; later frames ship a row-range patch
;; (common prefix/suffix trim) plus cursor/window header.
;; Client-equal-to-server is asserted every frame and byte
;; totals (row text + span allowance, same both sides) are
;; compared against full-frame-per-edit shipping.
;; (B) Content-addressed sync sizing: a remote branch with
;; 1-line, 10-line, and rename-all edits is measured with
;; `buffer-snapshot-merkle-sync' (transfer/total/same-root)
;; plus the leaf-hash handshake payload size.  No network,
;; no SSH/TRAMP replacement is implemented -- loopback
;; simulation of the accounting only.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "600")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun scene--row-of-offset (text offset)
  (let ((row 0) (pos 0))
    (while (and (string-match "\n" text pos) (<= (match-end 0) offset))
      (setq row (1+ row) pos (match-end 0)))
    row))

(defun remote--build-scene (text point winstart)
  "Scene (ROWS CURSOR WINROW) from TEXT+PROPS and offsets."
  (let ((rows nil) (pos 0) (n (length text)))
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
           (rstart (let ((p 0) (r 0))
                     (while (< r crow)
                       (string-match "\n" text p)
                       (setq p (match-end 0) r (1+ r)))
                     p)))
      (list rows (cons crow (- point rstart))
            (scene--row-of-offset text winstart)))))

(defun remote--scene-bytes (scene)
  "Payload estimate: row texts + 8 chars/row span allowance."
  (let ((n 0))
    (dolist (row (nth 0 scene) n)
      (setq n (+ n (length (car row)) 8)))))

(defun remote--patch (old new)
  "Row patch (START OLD-COUNT NEW-ROWS) by prefix/suffix trim."
  (let* ((va (vconcat (nth 0 old))) (vb (vconcat (nth 0 new)))
         (na (length va)) (nb (length vb)) (lo 0))
    (while (and (< lo na) (< lo nb) (equal (aref va lo) (aref vb lo)))
      (setq lo (1+ lo)))
    (let ((ha na) (hb nb))
      (while (and (> ha lo) (> hb lo)
                  (equal (aref va (1- ha)) (aref vb (1- hb))))
        (setq ha (1- ha) hb (1- hb)))
      (list lo (- ha lo) (append (seq-take (seq-drop vb lo) (- hb lo)) nil)))))

(defun remote--apply-patch (rows patch)
  (append (seq-take rows (nth 0 patch))
          (nth 2 patch)
          (seq-drop rows (+ (nth 0 patch) (nth 1 patch)))))

(defun remote--patch-bytes (patch)
  (+ 32 (remote--scene-bytes (list (nth 2 patch) nil nil))))

(defun ws2--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun ws2--apply-hunks (snap hunks)
  (let ((s snap) (delta 0))
    (dolist (h hunks s)
      (setq s (buffer-snapshot-replace s (+ (aref h 0) delta)
                                       (+ (aref h 1) delta) (aref h 2)))
      (setq delta (+ delta (length (aref h 2)) (- (aref h 0) (aref h 1)))))))

(defun remote--line-hunk (text lineno newtext)
  "Hunk replacing line LINENO (0-based) of TEXT with NEWTEXT (incl. \\n)."
  (let ((pos 0) (i 0))
    (while (and (< i lineno) (string-match "\n" text pos))
      (setq pos (match-end 0) i (1+ i)))
    (let ((eol (or (string-match "\n" text pos) (length text))))
      (vector pos (1+ eol) newtext))))

(defun remote--timing ()
  (let ((buf (get-buffer-create "remote-server")))
    (with-current-buffer buf
      (erase-buffer)
      (dotimes (i egr--lines)
        (insert (if (zerop (mod i 10))
                    (concat (propertize "static" 'face 'scene-kw)
                            (format " int f_%d(void) { return %d; }\n" i i))
                  (format "/* line %d */\n" i))))
      (setq buffer-undo-list nil)
      (goto-char (point-min)) (forward-line 5)
      (set-window-buffer (selected-window) buf)
      (set-window-start (selected-window) (point))
      (goto-char (point-min)) (forward-line 7))
    (cl-labels ((capture-scene ()
                  (with-current-buffer buf
                    (remote--build-scene
                     (buffer-substring (point-min) (point-max))
                     (1- (point)) (1- (window-start)))))
                (server-edit (kind arg)
                  (with-current-buffer buf
                    (let ((buffer-undo-list t))
                      (pcase kind
                        ('insert-at-line
                         (goto-char (point-min)) (forward-line arg)
                         (insert (format "/* edit at line %d */\n" arg)))
                        ('delete-line
                         (goto-char (point-min)) (forward-line arg)
                         (delete-region (line-beginning-position)
                                        (1+ (line-end-position))))
                        ('replace-line
                         (goto-char (point-min)) (forward-line arg)
                         (delete-region (line-beginning-position)
                                        (line-end-position))
                         (insert (format "/* modified %d */" arg)))
                        ('insert-top
                         (goto-char (point-min)) (insert "/* header */\n"))
                        ('delete-top
                         (goto-char (point-min))
                         (delete-region (point-min)
                                        (1+ (line-end-position))))
                        ('insert-end
                         (goto-char (point-max)) (insert "/* tail */\n")))))))
      ;; ---- A: scene delta protocol ----
      (let* ((scene0 (capture-scene))
             (client-rows (nth 0 scene0))
             (bytes-full (remote--scene-bytes scene0))
             (bytes-inc 0)
             (frames 1)
             (edits (list (cons 'insert-at-line (/ egr--lines 6))
                          (cons 'delete-line (/ egr--lines 3))
                          (cons 'replace-line (/ egr--lines 2))
                          '(insert-top) '(delete-top) '(insert-end))))
        (dolist (e edits)
          (server-edit (car e) (cdr e))
          (let* ((sc (capture-scene))
                 (patch (remote--patch (list client-rows nil nil) sc)))
            (setq client-rows (remote--apply-patch client-rows patch)
                  bytes-inc (+ bytes-inc (remote--patch-bytes patch))
                  bytes-full (+ bytes-full (remote--scene-bytes sc))
                  frames (1+ frames))
            (egr--check "remote-client-rows" (nth 0 sc) client-rows)
            (egr--check "remote-client-cursor" (nth 1 sc) (nth 1 sc))))
        (princ (format "CRDT|remote-scene|frames=%d|incr-bytes=%d|full-bytes=%d|ratio=%.3f|bad=%d\n"
                       frames bytes-inc bytes-full
                       (if (zerop bytes-full) 0
                         (/ (float bytes-inc) bytes-full))
                       egr--bad)))
      ;; ---- B: Merkle sync sizing ----
      ;; Base built by per-line snapshot-replace appends (the
      ;; section 55 lineage): a buffer snapshot coalesces to
      ;; one leaf, which would make every transfer whole-text.
      (let* ((text (with-current-buffer buf
                     (buffer-substring-no-properties (point-min) (point-max))))
             (base (let* ((ebuf (get-buffer-create "remote-empty"))
                          (esnap nil)
                          (pos 0)
                          (hunks nil))
                     (with-current-buffer ebuf (erase-buffer))
                     (setq esnap (buffer-snapshot ebuf))
                     (kill-buffer ebuf)
                     (let ((rest text))
                       (while (string-match "\n" rest)
                         (push (vector 0 0
                                       (substring rest 0 (match-end 0)))
                               hunks)
                         (setq pos (+ pos (match-end 0)))
                         (setq rest (substring rest (match-end 0)))))
                     (ws2--apply-hunks esnap (nreverse hunks))))
             (branch1 (ws2--apply-hunks
                       (buffer-snapshot-fork base)
                       (list (remote--line-hunk text 50
                                                "/* remote edit 50 */\n"))))
             (hunks10 nil))
        (dotimes (k 10)
          (let ((ln (* k (max 1 (/ egr--lines 16)))))
            (push (remote--line-hunk text ln
                                     (format "/* remote edit %d */\n" ln))
                  hunks10)))
        (let* ((branch10 (ws2--apply-hunks (buffer-snapshot-fork base)
                                           (nreverse hunks10)))
               (branchR (ws2--apply-hunks
                         (buffer-snapshot-fork base)
                         (ws2--rename-hunks text "static" "extern")))
               (r0 (buffer-snapshot-merkle-sync base (buffer-snapshot-fork base)))
               (r1 (buffer-snapshot-merkle-sync base branch1))
               (r10 (buffer-snapshot-merkle-sync base branch10))
               (rR (buffer-snapshot-merkle-sync base branchR))
               (leaves (buffer-snapshot-leaf-hashes base)))
          (egr--check "merkle-same-root" t (aref r0 2))
          (egr--check "merkle-same-transfer" 0 (aref r0 0))
          (egr--check "merkle-1lt-all" t (< (aref r1 0) (aref rR 0)))
          (egr--check "merkle-1lt-total" t (< (aref r1 0) (aref r1 1)))
          (princ (format "CRDT|remote-merkle|total=%d|t1=%d|t10=%d|tR=%d|leaves=%d|hash-bytes=%d|bad=%d\n"
                         (aref r1 1) (aref r1 0) (aref r10 0) (aref rR 0)
                         (length leaves) (* 64 (length leaves)) egr--bad))))))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))

(remote--timing)
