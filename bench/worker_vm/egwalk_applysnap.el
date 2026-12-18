;;; egwalk_applysnap.el --- rope-primary apply of a snapshot -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 418 (M2.2 rope-primary
;; direction).  `crdt--apply-snapshot' turns a snapshot
;; into a buffer edit: hunks are diffed between the
;; buffer's rope mirror and the snapshot's immutable
;; rope (the rope is the source), then applied through
;; replace_range so hooks run and the mirror follows.
;; Bench: a round trip (snapshot before edits, apply to
;; go back; snapshot after, apply to go forward;
;; no-op when equal), gap moved into the middle before
;; applying, multi-hunk distant edits, applying into a
;; different buffer, multibyte text, an ASCII
;; cross-multibyteness apply, narrowed-buffer refusal,
;; and the C mirror gate enabled throughout (a stale
;; mirror would abort, not just fail a check).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(setq crdt-mirror-check t)
(crdt--replay-clear)

;;;; Round trip on one buffer.

(with-temp-buffer
  (let ((t1 (concat "alpha " (string #xE9) " beta\ngamma "
                   (string #x4E2D #x6587) "\n")))
    (insert t1)
    (let ((s1 (buffer-snapshot)))
      (goto-char 6) (insert "INSERTED ")
      (delete-region 2 4)
      (goto-char (point-max)) (insert (string #x20AC) " tail")
      (let ((t2 (buffer-substring-no-properties (point-min) (point-max)))
            (s2 (buffer-snapshot)))
        ;; Move the gap into the middle before applying.
        (goto-char (/ (point-max) 2))
        (egr--check "applysnap-back-hunks" t (> (crdt--apply-snapshot s1) 0))
        (egr--check "applysnap-back" t1 (buffer-string))
        (egr--check "applysnap-back-mirror" t1
                    (buffer-snapshot-text (buffer-snapshot)))
        (egr--check "applysnap-fwd-hunks" t (> (crdt--apply-snapshot s2) 0))
        (egr--check "applysnap-fwd" t2 (buffer-string))
        (egr--check "applysnap-fwd-mirror" t2
                    (buffer-snapshot-text (buffer-snapshot)))
        (egr--check "applysnap-noop" 0 (crdt--apply-snapshot s2))
        (egr--check "applysnap-no-repairs" 0 (crdt-mirror-repairs))))))

;;;; Multi-hunk: two distant edits.

(with-temp-buffer
  ;; Multi-leaf text: with one leaf the two edits would share it and
  ;; the diff would (correctly) report a single merged hunk.
  (insert (mapconcat (lambda (i) (format "line %d\n" i))
                     (number-sequence 1 3000) ""))
  (let ((s1 (buffer-snapshot)))
    (goto-char 3000) (insert "MARK-A ")
    (goto-char (- (point-max) 3000)) (insert "MARK-B ")
    (let ((s2 (buffer-snapshot)))
      (egr--check "applysnap-multi-hunks" t (>= (crdt--apply-snapshot s1) 2))
      (egr--check "applysnap-multi-a-gone" nil
                  (string-match-p "MARK-A" (buffer-string)))
      (egr--check "applysnap-multi-b-gone" nil
                  (string-match-p "MARK-B" (buffer-string)))
      (crdt--apply-snapshot s2)
      (egr--check "applysnap-multi-b-back" t
                  (and (string-match-p "MARK-B" (buffer-string)) t)))))

;;;; Apply into another buffer (snapshot is self-contained).

(with-temp-buffer
  (insert (concat "source text " (string #xE9 #x20AC)))
  (let ((s (buffer-snapshot))
        (expected (buffer-substring-no-properties (point-min) (point-max))))
    (with-temp-buffer
      (insert "junk to be replaced entirely")
      (crdt--apply-snapshot s)
      (egr--check "applysnap-other-buffer" expected (buffer-string)))))

;;;; ASCII text across multibyteness.

(with-temp-buffer
  (insert "ascii only text")
  (let ((s (buffer-snapshot)))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert "different bytes")
      (crdt--apply-snapshot s)
      (egr--check "applysnap-unibyte" "ascii only text" (buffer-string)))))

;;;; Narrowed buffer is refused.

(with-temp-buffer
  (insert "abcdef")
  (let ((s (buffer-snapshot)))
    (narrow-to-region 2 5)
    (egr--check "applysnap-narrow-refused" t
                (condition-case nil
                    (progn (crdt--apply-snapshot s) nil)
                  (error t)))))

;;;; The applies went through the engine: records exist.

(egr--check "applysnap-recorded" t (> (length crdt-replay-log) 0))

(setq crdt-mirror-check nil)
(crdt--replay-clear)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
