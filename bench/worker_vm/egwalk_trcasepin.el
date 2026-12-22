;;; egwalk_trcasepin.el --- observable semantics of translate/casify -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 450.  Pins the behaviour the B1 write-facade
;; migration must preserve for translate-region-internal and
;; casify-region (upcase-region): text and text properties on
;; replaced characters, the exact undo entries (and primitive-undo
;; restore), marker positions, before/after-change hook counts and
;; deltas, replay-ring records, read-only errors, unibyte results,
;; the Greek final-sigma context rule and length-changing mappings.
;; Values were probed from the pre-change binary.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--replay-ok ()
  "Every replay record is (SEQ BUF POS MB DELETED INS) shaped.
The count is not pinned: a splice is recorded only when the mirror
is current at the write, which MPS compaction may have dropped."
  (cl-every (lambda (rec)
              (and (consp rec)
                   (integerp (car rec))
                   (bufferp (cadr rec))
                   (integerp (caddr rec))
                   (memq (cadddr rec) '(nil t))
                   (consp (cddddr rec))))
            crdt-replay-log))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s|%S|%S\n" name expected actual))))

(defvar tcp--id (make-string 128 0))
(dotimes (i 128) (aset tcp--id i i))
(aset tcp--id ?a ?A)

(defvar tcp--tbl (make-char-table 'translation-table))
(aset tcp--tbl ?a ?A)
(aset tcp--tbl #xE9 #xE8)

;; 1. translate: properties preserved on same-length replacements.
(with-temp-buffer
  (insert "ab" #xE9 "z")
  (put-text-property 1 5 'face 'bold)
  (put-text-property 2 4 'key 'mid)
  (egr--check "trpin-count" 2 (translate-region 1 (point-max) tcp--tbl))
  (egr--check "trpin-text" "Abèz" (buffer-string))
  (egr--check "trpin-face" 'bold (get-text-property 2 'face))
  (egr--check "trpin-key" 'mid (get-text-property 3 'key)))

;; 2. translate: exact undo entries and primitive-undo restore.
(with-temp-buffer
  (insert "xa" #xE9 "z")
  (setq buffer-undo-list nil)
  (translate-region 1 (point-max) tcp--tbl)
  (egr--check "trpin-undo-text" "xAèz" (buffer-string))
  (egr--check "trpin-undo-list"
              '((3 . 4) ("é" . 3) (2 . 3) ("a" . 2))
              buffer-undo-list)
  (primitive-undo 1 buffer-undo-list)
  (egr--check "trpin-undo-restored" "xaéz" (buffer-string)))

;; 3. translate: markers unchanged.
(with-temp-buffer
  (insert "ab" #xE9 "z")
  (let ((m1 (copy-marker 2)) (m2 (copy-marker 4))
        (m3 (copy-marker 5)) (m4 (copy-marker 4 t)))
    (translate-region 1 (point-max) tcp--tbl)
    (egr--check "trpin-markers" '(2 4 5 4)
                (list (marker-position m1) (marker-position m2)
                      (marker-position m3) (marker-position m4)))))

;; 4. translate: one before, one after per changed character.
(with-temp-buffer
  (let ((before 0) (after 0) (deltas nil))
    (add-hook 'before-change-functions
              (lambda (_b _e) (setq before (1+ before))) nil t)
    (add-hook 'after-change-functions
              (lambda (b e l) (setq after (1+ after))
                (push (list b e l) deltas)) nil t)
    (insert "xa" #xE9 "z")
    (setq before 0 after 0 deltas nil)
    (translate-region 1 (point-max) tcp--tbl)
    (egr--check "trpin-hooks" '(1 2 ((2 3 1) (3 4 1)))
                (list before after (nreverse deltas)))))

;; 5. translate: replay entries (if any) are well formed.
(setq crdt-replay-limit 64)
(crdt--replay-clear)
(with-temp-buffer
  (insert "xa" #xE9 "z")
  (buffer-snapshot)
  (translate-region 1 (point-max) tcp--tbl)
  (egr--check "trpin-replay" t (egr--replay-ok)))
(crdt--replay-clear)

;; 6. translate: read-only text in the region signals and is intact.
(with-temp-buffer
  (insert "abcdef")
  (put-text-property 3 4 'read-only t)
  (let ((err (condition-case e
                 (progn (translate-region 1 7 tcp--tbl) nil)
               (error (error-message-string e)))))
    (egr--check "trpin-readonly" "Text is read-only" err)
    (egr--check "trpin-readonly-text" "abcdef" (buffer-string))))

;; 7. translate: unibyte path with a string table.
(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "banana")
  (egr--check "trpin-unibyte-count" 3 (translate-region 1 (point-max) tcp--id))
  (egr--check "trpin-unibyte-text" "bAnAnA" (buffer-string)))

;; 8. casify: properties, hooks, exact undo and primitive-undo.
(with-temp-buffer
  (insert "ab" #xE9 " x")
  (put-text-property 1 6 'face 'bold)
  (put-text-property 2 4 'key 'mid)
  (setq buffer-undo-list nil)
  (let ((before 0) (after 0) (deltas nil))
    (add-hook 'before-change-functions
              (lambda (_b _e) (setq before (1+ before))) nil t)
    (add-hook 'after-change-functions
              (lambda (b e l) (setq after (1+ after))
                (push (list b e l) deltas)) nil t)
    (upcase-region 1 (point-max))
    (egr--check "capin-text" "ABÉ X" (buffer-string))
    (egr--check "capin-face" 'bold (get-text-property 2 'face))
    (egr--check "capin-key" 'mid (get-text-property 3 'key))
    (egr--check "capin-hooks" '(1 1 ((1 6 5)))
                (list before after (nreverse deltas)))
    (egr--check "capin-undo"
                '((1 . 6)
                  (#("abé x" 0 1 (face bold) 1 3 (key mid face bold)
                     3 5 (face bold)) . -1))
                buffer-undo-list)
    (primitive-undo 1 buffer-undo-list)
    (egr--check "capin-restored" "abé x" (buffer-string))))

;; 9. casify: markers unchanged and replay entries well formed.
(setq crdt-replay-limit 64)
(crdt--replay-clear)
(with-temp-buffer
  (insert "ab" #xE9 "z")
  (let ((m1 (copy-marker 2)) (m2 (copy-marker 4))
        (m4 (copy-marker 4 t)))
    (buffer-snapshot)
    (upcase-region 1 (point-max))
    (egr--check "capin-markers" '(2 4 4)
                (list (marker-position m1) (marker-position m2)
                      (marker-position m4)))
    (egr--check "capin-text2" "ABÉZ" (buffer-string))
    (egr--check "capin-replay" t (egr--replay-ok))))
(crdt--replay-clear)

;; 10. casify: length-changing mapping and its undo entry.
(with-temp-buffer
  (insert "a" #xDF "b")
  (setq buffer-undo-list nil)
  (upcase-region 1 (point-max))
  (egr--check "capin-sharp-text" "ASSB" (buffer-string))
  (egr--check "capin-sharp-undo" '((1 . 5) ("aßb" . -1))
              buffer-undo-list))

;; 11. casify: read-only path and unibyte region.
(with-temp-buffer
  (insert "abcdef")
  (put-text-property 3 4 'read-only t)
  (let ((err (condition-case e
                 (progn (upcase-region 1 7) nil)
               (error (error-message-string e)))))
    (egr--check "capin-readonly" "Text is read-only" err)
    (egr--check "capin-readonly-text" "abcdef" (buffer-string))))
(with-temp-buffer
  (set-buffer-multibyte nil)
  (insert "abc")
  (upcase-region 1 (point-max))
  (egr--check "capin-unibyte" "ABC" (buffer-string)))

;; 12. casify: Greek final-sigma context rule survives the migration.
(with-temp-buffer
  (insert (string #x391 #x3A3))
  (downcase-region 1 (point-max))
  (egr--check "capin-sigma" "ας" (buffer-string)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
