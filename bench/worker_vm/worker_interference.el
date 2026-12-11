;;; worker_interference.el --- main-thread stalls under decode -*- lexical-binding: t; -*-

;; Run under the worker build (threads enabled), from the source tree:
;;
;;   ./src/emacs -Q --batch -l bench/worker_vm/worker_interference.el
;;
;; WI_ARM selects one arm (or a comma-separated list) in a fresh process,
;; which is how section 27.1 of WORKER_VM.md was measured:
;;
;;   WI_ARM=worker-chunk taskset -c 4 ./src/emacs -Q --batch \
;;     -l bench/worker_vm/worker_interference.el
;;
;; Without WI_ARM all arms run in one process and share heap state.
;;
;; A synthetic JSON array of about 580 kB stands in for a large LSP
;; payload.  The main thread performs a tiny edit per iteration and
;; yields to other threads, like an idle UI event loop.  The important
;; number is not the main thread's own work: it is how long the main
;; thread is locked out of the global Lisp lock while a worker holds it.
;; That is read from the worker-VM diagnostics counters
;; `worker-ui-lock-waits', `-wait-us', `-wait-max-us', `-blocks',
;; `-block-us', `-spin-us', and `worker-ui-handoffs', not from wall
;; clock around `thread-yield', so the accounting is exactly the lock
;; path.
;;
;; The same decode runs inline on the main thread, on a worker that
;; never yields, on a worker that yields after each whole payload, and
;; on a worker that decodes the payload in four chunks and yields
;; between chunks.  The worker thread is created with ISOLATED non-nil,
;; as the worker-VM service does.

(require 'json)
(require 'cl-lib)
(require 'subr-x)

(defvar wi--gaps nil)
(defvar wi--payload nil)
(defvar wi--chunks nil)

(defun wi--json-items (start count)
  "Return JSON for COUNT completion items starting at index START."
  (let ((items nil))
    (dotimes (i count)
      (let ((k (+ start i)))
        (push (list :label (format "member_%04d" k)
                    :detail "int"
                    :kind 5
                    :sortText (format "%08d" k)
                    :insertText (format "member_%04d" k))
              items)))
    (json-serialize (list :isIncomplete :json-false
                          :items (vconcat items))
                    :null-object nil :false-object :json-false)))

(defun wi--parse (payload)
  "Decode PAYLOAD once in a temporary buffer."
  (with-temp-buffer
    (insert payload)
    (goto-char (point-min))
    (json-parse-buffer :object-type 'plist
                       :null-object nil
                       :false-object :json-false)))

(defun wi--spin (seconds payloads yield)
  "Do tiny edits for SECONDS, decoding PAYLOADS each iteration.
YIELD means hand the global lock to other threads at the end of each
iteration, like an idle UI event loop."
  (let ((end (+ (float-time) seconds))
        (last (float-time)))
    (with-temp-buffer
      (while (< (float-time) end)
        (insert "x")
        (delete-char -1)
        (dolist (payload payloads)
          (wi--parse payload))
        (let ((now (float-time)))
          (push (- now last) wi--gaps)
          (setq last now))
        (when yield
          (thread-yield))))))

(defun wi--percentile (sorted p)
  (nth (min (1- (length sorted)) (floor (* (length sorted) p))) sorted))

(defun wi--measure-parses (tag payloads iterations)
  "Parse PAYLOADS ITERATIONS times, print the duration distribution."
  (let ((times nil))
    (dotimes (_ iterations)
      (let ((t0 (float-time)))
        (dolist (payload payloads)
          (wi--parse payload))
        (push (* 1000 (- (float-time) t0)) times)))
    (let* ((sorted (sort times #'<))
           (n (length sorted))
           (p50 (wi--percentile sorted 0.5))
           (p99 (wi--percentile sorted 0.99))
           (max (car (last sorted))))
      (let ((mean (/ (cl-reduce #'+ times) n)))
        (princ (format "WI|%s|parse|n=%d|mean=%.2f|p50=%.2f|p99=%.2f|max=%.2f\n"
                       tag n mean p50 p99 max))))))

(defun wi--gaps-report (tag values)
  "Print gap percentiles for VALUES, converted to milliseconds."
  (let* ((sorted (sort (copy-sequence values) #'<))
         (n (length sorted))
         (p50 (wi--percentile sorted 0.5))
         (p99 (wi--percentile sorted 0.99))
         (max (car (last sorted)))
         (over5 (cl-count-if (lambda (g) (> g 0.005)) values))
         (over16 (cl-count-if (lambda (g) (> g 0.016)) values)))
    (princ (format "WI|%s|work|n=%d|p50=%.2f|p99=%.2f|max=%.2f|over5=%d|over16=%d\n"
                   tag n (* 1000 p50) (* 1000 p99) (* 1000 max)
                   over5 over16))))

(defconst wi--counter-names
  '((waits . worker-ui-lock-waits)
    (wait-us . worker-ui-lock-wait-us)
    (wait-max-us . worker-ui-lock-wait-max-us)
    (blocks . worker-ui-lock-blocks)
    (block-us . worker-ui-lock-block-us)
    (spin-us . worker-ui-lock-spin-us)
    (handoffs . worker-ui-handoffs)))

(defun wi--counters ()
  "Return a plist of the worker-VM UI lock counters."
  (let ((result nil))
    (dolist (entry wi--counter-names)
      (push (cons (car entry) (funcall (cdr entry))) result))
    (nreverse result)))

(defun wi--counter-report (tag before after)
  "Report the lock-wait deltas between BEFORE and AFTER for TAG."
  (let ((waits (- (cdr (assq 'waits after)) (cdr (assq 'waits before))))
        (wait-us (- (cdr (assq 'wait-us after)) (cdr (assq 'wait-us before))))
        (blocks (- (cdr (assq 'blocks after)) (cdr (assq 'blocks before))))
        (block-us (- (cdr (assq 'block-us after)) (cdr (assq 'block-us before))))
        (spin-us (- (cdr (assq 'spin-us after)) (cdr (assq 'spin-us before))))
        (handoffs (- (cdr (assq 'handoffs after)) (cdr (assq 'handoffs before))))
        (max-us (cdr (assq 'wait-max-us after)))
        (max-before (cdr (assq 'wait-max-us before))))
    (let ((mean (/ (if (zerop waits) 0 wait-us) (max 1 waits))))
      (princ (format "WI|%s|lock|waits=%d|mean=%.1f|max=%d|new-max=%s|blocks=%d|block-us=%d|spin-us=%d|handoffs=%d\n"
                     tag waits mean max-us (if (> max-us max-before) "yes" "no")
                     blocks block-us spin-us handoffs)))))

(defun wi--worker-loop (end payloads yield)
  "Decode PAYLOADS repeatedly until END.
When YIELD is non-nil, yield after each decode.  Return the count."
  (let ((n 0))
    (while (< (float-time) end)
      (dolist (payload payloads)
        (wi--parse payload)
        (setq n (1+ n))
        (when yield
          (thread-yield))))
    n))

(defun wi--arm (tag seconds payloads worker-payloads worker-yield)
  "Run one measurement arm.
Decode PAYLOADS on the main thread.  When WORKER-PAYLOADS is non-nil,
start an isolated worker decoding them (in chunks), yielding when
WORKER-YIELD is non-nil."
  (setq wi--gaps nil)
  (let ((before (wi--counters))
        (worker nil)
        (parses 0))
    (when worker-payloads
      (let ((end (+ (float-time) seconds)))
        (setq worker (make-thread
                      (lambda () (wi--worker-loop end worker-payloads worker-yield))
                      tag nil t)))
      (sleep-for 0.01))
    (wi--spin seconds payloads t)
    (when worker
      (setq parses (thread-join worker)))
    (let ((after (wi--counters)))
      (wi--counter-report tag before after)
      (wi--gaps-report tag (nreverse wi--gaps))
      (when worker
        (princ (format "WI|%s|parses=%d\n" tag parses))))))

(setq wi--payload (wi--json-items 0 6000))
(setq wi--chunks (list (wi--json-items 0 1500)
                       (wi--json-items 1500 1500)
                       (wi--json-items 3000 1500)
                       (wi--json-items 4500 1500)))
(princ (format "WI|payload|bytes=%d|chunk=%d\n"
               (length wi--payload)
               (length (car wi--chunks))))
(wi--measure-parses "whole" (list wi--payload) 50)
(wi--measure-parses "chunk" wi--chunks 50)
;; Parse cost by chunk size, same item shape: 300 items is about 29 KB,
;; 600 about 58 KB, 1200 about 116 KB.
(wi--measure-parses "items-300" (list (wi--json-items 0 300)) 50)
(wi--measure-parses "items-600" (list (wi--json-items 0 600)) 50)
(wi--measure-parses "items-1200" (list (wi--json-items 0 1200)) 50)

(let* ((spec (or (getenv "WI_ARM")
                 "baseline,inline,worker-tight,worker-yield,worker-chunk,baseline-after"))
       (seconds (if (getenv "WI_SECONDS")
                    (string-to-number (getenv "WI_SECONDS"))
                  0.6)))
  (dolist (name (split-string spec "," t))
    (cond ((equal name "baseline")
           (wi--arm name seconds nil nil nil))
          ((equal name "inline")
           (wi--arm name seconds (list wi--payload) nil nil))
          ((equal name "worker-tight")
           (wi--arm name seconds nil (list wi--payload) nil))
          ((equal name "worker-yield")
           (wi--arm name seconds nil (list wi--payload) t))
          ((equal name "worker-chunk")
           (wi--arm name seconds nil wi--chunks t))
          ((equal name "baseline-after")
           (wi--arm name seconds nil nil nil))
          (t (error "Unknown WI_ARM %s" name))))
  (princ "WORKER INTERFERENCE done\n"))

;;; worker_interference.el ends here
