;;; egwalk_replayseq.el --- causal order and per-buffer replay -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 410 (sections 86.1/86.2 cross-
;; thread order).  Replay records now carry a global
;; causal sequence number and the recording buffer:
;; (SEQ BUF POS MB DEL INS).  Two worker threads edit
;; two different buffers concurrently; after they
;; join the exported ring is checked for a strict
;; total order (unique, increasing seq in the sorted
;; export, decreasing in ring order), grouped by
;; buffer, and each group is replayed from that
;; buffer's initial text to exactly its final text --
;; including after a forced GC, proving the ring's
;; rope roots stay valid across collection.
;;
;; This is the ordering/identity machinery a
;; cross-worker time-travel log needs first; the
;; full per-VM rings with channel events are still
;; out of scope.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun rsq--materialize (recs initial)
  "Apply RECS (oldest first) to INITIAL; return the text."
  (with-temp-buffer
    (insert initial)
    (dolist (rec recs)
      (let* ((pos (crdt--replay-pos rec))
             (del (crdt--replay-deleted-text rec))
             (ins (crdt--replay-inserted-text rec)))
        (unless (equal (buffer-substring-no-properties
                        pos (+ pos (length del)))
                       del)
          (error "replay mismatch at %d" pos))
        (goto-char pos)
        (delete-region pos (+ pos (length del)))
        (insert ins)))
    (buffer-substring-no-properties (point-min) (point-max))))

(setq crdt-replay-limit 256)
(crdt--replay-clear)

(let* ((a (get-buffer-create " rsq-a"))
       (b (get-buffer-create " rsq-b"))
       (initial-a "base A\n")
       (initial-b "base B\n"))
  (dolist (pair (list (cons a initial-a) (cons b initial-b)))
    (with-current-buffer (car pair)
      (erase-buffer)
      (insert (cdr pair))
      ;; The ring records only incremental splices: mirror first.
      (buffer-snapshot)))

  (let* ((ta (make-thread
              (lambda ()
                (with-current-buffer a
                  (dotimes (i 6)
                    (goto-char (point-max))
                    (insert (format "a%d " i)))))))
         (tb (make-thread
              (lambda ()
                (with-current-buffer b
                  (dotimes (i 6)
                    (goto-char (point-max))
                    (insert (format "b%d " i))))))))
    (thread-join ta)
    (thread-join tb))

  (let* ((final-a (with-current-buffer a
                    (buffer-substring-no-properties (point-min) (point-max))))
         (final-b (with-current-buffer b
                    (buffer-substring-no-properties (point-min) (point-max))))
         (ring (append crdt-replay-log nil))
         (sorted (append (crdt--replay-sorted) nil))
         (seqs (mapcar #'crdt--replay-seq sorted))
         (ring-seqs (mapcar #'crdt--replay-seq ring)))

    ;; Total order: unique and strictly increasing when sorted.
    (egr--check "replayseq-unique" t
                (= (length seqs) (length (delete-dups (copy-sequence seqs)))))
    (egr--check "replayseq-increasing" t
                (cl-every #'< seqs (cdr seqs)))
    ;; Ring order (newest first) is the reverse.
    (egr--check "replayseq-ring-desc" (reverse seqs) ring-seqs)

    ;; Every record names one of the two buffers.
    (egr--check "replayseq-buffers" t
                (cl-every (lambda (r)
                            (memq (crdt--replay-buffer r) (list a b)))
                          sorted))

    ;; Per-buffer replay from the initial text.
    (dolist (case (list (list a initial-a final-a)
                        (list b initial-b final-b)))
      (let* ((buf (nth 0 case))
             (recs (cl-remove-if-not
                    (lambda (r) (eq (crdt--replay-buffer r) buf))
                    sorted)))
        (egr--check (format "replayseq-replay-%s" (buffer-name buf))
                    (nth 2 case)
                    (rsq--materialize recs (nth 1 case)))
        ;; Still exact after a forced GC (roots are traced).
        (garbage-collect)
        (egr--check (format "replayseq-replay-gc-%s" (buffer-name buf))
                    (nth 2 case)
                    (rsq--materialize recs (nth 1 case))))))

  (kill-buffer a)
  (kill-buffer b))

(crdt--replay-clear)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
