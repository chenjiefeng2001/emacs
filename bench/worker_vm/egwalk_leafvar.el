;;; egwalk_leafvar.el --- runtime-tunable rope leaf size  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 100.  `buffer-snapshot-rope--leaf-chars'
;; (default 1024) replaces the compile-time ROPE_LEAF_CHARS:
;; ropes built after a change use the new nominal size.
;; For a 20000-char buffer at settings 4096/1024/512, leaf
;; counts rise and one-char-edit Merkle transfer falls
;; monotonically; non-positive/non-fixnum settings fall back
;; to the default leaf count.  Existing snapshots keep their
;; shapes when the variable changes.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let* ((buf (get-buffer-create "leafvar"))
       (text (make-string 20000 ?a))
       (results nil))
  (cl-labels ((measure (setting)
                (setq buffer-snapshot-rope--leaf-chars setting)
                (with-current-buffer buf
                  (erase-buffer)
                  (insert text))
                (let* ((snap (buffer-snapshot buf))
                       (branch (buffer-snapshot-replace snap 10000 10001 "b"))
                       (r (buffer-snapshot-merkle-sync snap branch)))
                  (cons (buffer-snapshot-rope-leaves snap) (aref r 0)))))
    (dolist (s '(4096 1024 512))
      (let ((m (measure s)))
        (push (cons s m) results)
        (princ (format "CRDT|leafvar|setting=%d|leaves=%d|t1=%d\n"
                       s (car m) (cdr m)))))
    (setq results (nreverse results))
    (egr--check "leafvar-order-leaves" t
                (and (< (car (cdr (assq 4096 results)))
                        (car (cdr (assq 1024 results))))
                     (< (car (cdr (assq 1024 results)))
                        (car (cdr (assq 512 results))))))
    (egr--check "leafvar-order-t1" t
                (and (> (cdr (cdr (assq 4096 results)))
                        (cdr (cdr (assq 1024 results))))
                     (> (cdr (cdr (assq 1024 results)))
                        (cdr (cdr (assq 512 results))))))
    ;; Invalid settings fall back to the default (1024) count.
    (egr--check "leafvar-zero-default" (car (cdr (assq 1024 results)))
                (car (measure 0)))
    (egr--check "leafvar-sym-default" (car (cdr (assq 1024 results)))
                (car (measure 'bad)))
    (setq buffer-snapshot-rope--leaf-chars 1024)
    (princ (format "CRDT|done|bad=%d\n" egr--bad))))
