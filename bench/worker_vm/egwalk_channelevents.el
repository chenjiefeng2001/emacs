;;; egwalk_channelevents.el --- channel events in the causal log -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 420 (Wave 4.1: channel events).
;; channel-send / channel-receive are recorded in
;; `crdt-event-log' as (SEQ KIND CHANNEL QUEUED) with
;; sequence numbers from the same global counter as
;; the buffer replay ring.  Bench: a ping-pong between
;; the main thread and a worker over two channels --
;; sequence numbers unique and increasing in sorted
;; order, per channel the k-th send precedes the k-th
;; receive which precedes the (k+1)-th send (the FIFO
;; interleaving actually executed), the returned values
;; are exact, splice records drawn afterwards share
;; the same sequence space (strictly greater, no
;; duplicates when merged), the log survives a forced
;; GC, and the limit keeps only the newest records.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun cev--seqs (events channel kind)
  "Sequence numbers of EVENTS (oldest first) for CHANNEL/KIND."
  (mapcar #'car
          (cl-remove-if-not
           (lambda (e)
             (and (eq (nth 1 e) kind) (eq (nth 2 e) channel)))
           events)))

(defun cev--increasing-p (seqs)
  (cl-every #'< seqs (cdr seqs)))

(setq crdt-event-limit 256)
(crdt--event-clear)
(crdt--replay-clear)

(let ((ch1 (make-channel))
      (ch2 (make-channel))
      (results nil))
  (let ((th (make-thread
             (lambda ()
               (dotimes (_ 5)
                 (let ((v (channel-receive ch1)))
                   (channel-send ch2 (* 2 v))))))))
    (dotimes (i 5)
      (channel-send ch1 (1+ i))
      (push (channel-receive ch2) results))
    (thread-join th))

  (egr--check "channelevents-values" '(2 4 6 8 10) (nreverse results))

  (let* ((events (append crdt-event-log nil))   ; newest first
         (sorted (sort (copy-sequence events)
                       (lambda (a b) (< (car a) (car b)))))
         (seqs (mapcar #'car sorted)))
    (egr--check "channelevents-count" 20 (length events))
    (egr--check "channelevents-unique" t
                (= (length seqs) (length (delete-dups (copy-sequence seqs)))))
    (egr--check "channelevents-increasing" t (cev--increasing-p seqs))

    ;; Per-channel interleaving: s_k < r_k < s_{k+1}.
    (dolist (ch (list ch1 ch2))
      (let ((sends (cev--seqs sorted ch 'channel-send))
            (recvs (cev--seqs sorted ch 'channel-receive)))
        (egr--check "channelevents-sends" t (cev--increasing-p sends))
        (egr--check "channelevents-receives" t (cev--increasing-p recvs))
        (let ((ok t) (k 0))
          (dotimes (_ 5)
            (unless (and (< (nth k sends) (nth k recvs))
                         (or (= k 4)
                             (< (nth k recvs) (nth (1+ k) sends))))
              (setq ok nil))
            (setq k (1+ k)))
          (egr--check "channelevents-interleaved" t ok))))

    ;; A splice shares the sequence space: later and duplicate-free.
    (with-temp-buffer
      (insert "seq space")
      (buffer-snapshot)
      (insert " edit"))
    (let ((splice (car crdt-replay-log)))
      (egr--check (format "channelevents-splice-later-%S"
                          (crdt--replay-seq splice))
                  t (> (crdt--replay-seq splice) (apply #'max seqs)))
      (let ((merged (sort (cons (crdt--replay-seq splice) seqs) #'<)))
        (egr--check "channelevents-merged-unique" t
                    (= (length merged)
                       (length (delete-dups (copy-sequence merged)))))))

    ;; GC: the channel objects are traced by the log.
    (garbage-collect)
    (egr--check "channelevents-after-gc" (length events)
                (length crdt-event-log))))

;; Bounded log keeps the newest records.
(setq crdt-event-limit 6)
(crdt--event-clear)
(let ((ch (make-channel)))
  (dotimes (i 10)
    (channel-send ch i))
  (egr--check "channelevents-bounded" 6 (length crdt-event-log))
  (egr--check "channelevents-newest-first" 10 (nth 3 (car crdt-event-log))))

(setq crdt-event-limit 0)
(crdt--event-clear)
(crdt--replay-clear)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
