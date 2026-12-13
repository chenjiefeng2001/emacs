;;; egwalk_b3key.el --- keyed BLAKE3 node fingerprints  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 111.  `crdt-node-hash-key' (32-byte
;; string or nil) selects keyed vs unkeyed BLAKE3 for leaf
;; and node hashes.  Checks: keyed leaf hashes differ from
;; unkeyed everywhere; Merkle transfer counts are identical
;; keyed vs unkeyed (structure, not hash values); a
;; wrong-size key falls back to unkeyed exactly.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "600")))

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let* ((buf (get-buffer-create "b3key-main"))
       (texts nil))
  (dotimes (i egr--lines)
    (push (format "/* line %d */\n" i) texts))
  (setq texts (nreverse texts))
  (with-current-buffer buf
    (erase-buffer)
    (dolist (tx texts) (insert tx)))
  (let* ((snap (buffer-snapshot buf))
         (branch (buffer-snapshot-replace
                  (buffer-snapshot-fork snap) 5000 5001 "b"))
         (h0 (buffer-snapshot-leaf-hashes snap))
         (r0 (buffer-snapshot-merkle-sync snap branch)))
    (egr--check "b3key-default-nil" nil crdt-node-hash-key)
    (setq crdt-node-hash-key "0123456789abcdef0123456789abcdef")
    (let ((h1 (buffer-snapshot-leaf-hashes snap))
          (r1 (buffer-snapshot-merkle-sync snap branch)))
      (egr--check "b3key-leaf-differs" t (not (equal h0 h1)))
      (egr--check "b3key-leaf-count" (length h0) (length h1))
      (egr--check "b3key-transfer-equal" (aref r0 0) (aref r1 0))
      (egr--check "b3key-total-equal" (aref r0 1) (aref r1 1)))
    ;; Wrong-size key falls back to unkeyed exactly.
    (setq crdt-node-hash-key "0123456789abcdef0123456789abcde")
    (egr--check "b3key-wrongsize-fallback" h0
                (buffer-snapshot-leaf-hashes snap))
    (setq crdt-node-hash-key nil)
    (egr--check "b3key-restored" h0 (buffer-snapshot-leaf-hashes snap))
    (princ (format "CRDT|b3key|leaves=%d|transfer=%d|bad=%d\n"
                   (length h0) (aref r0 0) egr--bad)))
  (princ (format "CRDT|done|bad=%d\n" egr--bad)))
