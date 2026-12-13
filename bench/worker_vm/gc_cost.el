;;; gc_cost.el --- MPS collection cost vs live set and object shape  -*- lexical-binding: t; -*-

;;; Commentary:

;; Section 36 bench.  What makes a single MPS collection long?
;; Section 35 showed that the decode tail is collector CPU, 8-26 ms per
;; collection.  Section 36.1-36.2 showed that neither the commit limit
;; nor the young-generation capacity moves that number.  This file
;; varies the two remaining suspects in one process: retained live data
;; and the shape (size/number) of the garbage.
;;
;; Every allocation here dies immediately unless it is pushed onto
;; `gcc--live'; the collections are the ones MPS schedules on its own,
;; so their durations are directly comparable with the burst numbers.
;;
;; Run with:
;;   ./src/emacs -Q --batch -L bench/worker_vm -l bench/worker_vm/gc_cost.el

;;; Code:

(defvar gcc--live nil
  "Retained live objects, to vary the live set.")

(defvar gcc--total 0
  "Total completed collections already reported.")

(defvar gcc--scan-base '(0 0 0)
  "Scan counters at the last `gcc--sync', as (REFS OBJS BYTES).")

(defun gcc--sync ()
  "Forget the collections completed so far."
  (setq gcc--total (car (igc--gc-events)))
  (setq gcc--scan-base (igc--scan-counts)))

(defun gcc--new-events ()
  "Return events completed since the last `gcc--sync'."
  (let* ((s (igc--gc-events))
         (total (car s))
         (ev (cdr s))
         (n (- total gcc--total)))
    (setq gcc--total total)
    (when (> n 0)
      (last ev (min n (length ev))))))

(defun gcc--churn (mb shape)
  "Allocate MB megabytes of immediate garbage of SHAPE.
SHAPE is `big' (8 KB vectors), `mid' (10-element lists) or `small'
(two-word conses)."
  (let* ((bytes (* mb 1048576))
         (n (pcase shape
              ('big (/ bytes 8176))
              ('mid (/ bytes 160))
              ('small (/ bytes 16)))))
    (dotimes (_ n)
      (pcase shape
        ('big (make-vector 1022 nil))
        ('mid (make-list 10 nil))
        ('small (cons nil nil))))))

(defun gcc--retain (mb)
  "Keep roughly MB megabytes of small objects alive."
  (setq gcc--live nil)
  (let ((n (/ (* mb 1048576) 816)))
    (dotimes (_ n)
      (push (make-vector 100 nil) gcc--live))))

(defvar gcc--json-doc
  (let ((items nil))
    (dotimes (i 40)
      (push (format "{\"k%d\":{\"name\":\"symbol-%d\",\"kind\":%d,\"detail\":\"%s\"}}"
                    i i (+ i 5) (make-string 60 ?d))
            items))
    (concat "[" (mapconcat #'identity (nreverse items) ",") "]")))
;; ~4.9 KB, the same shape and object type as `jsonrpc--json-read'.

(defun gcc--churn-json (mb)
  "Allocate MB megabytes by decoding the JSON doc, as eglot does."
  (let ((n (/ (* mb 1048576) (string-bytes gcc--json-doc))))
    (dotimes (_ n)
      (json-parse-string gcc--json-doc :object-type 'plist
                         :null-object nil :false-object :json-false))))

(defun gcc--reset ()
  "Drop retained data and flush the heap."
  (setq gcc--live nil)
  (igc--collect)
  (igc--collect))

(defun gcc--report (phase tag)
  "Print the collections since the last sync, and the work they did."
  (let* ((evs (gcc--new-events))
         (now (igc--scan-counts))
         (drefs (- (nth 0 now) (nth 0 gcc--scan-base)))
         (dobjs (- (nth 1 now) (nth 1 gcc--scan-base)))
         (dbytes (- (nth 2 now) (nth 2 gcc--scan-base)))
         (n (length evs)))
    (if (null evs)
        (princ (format "GCC|%s|%s|none\n" phase tag))
      (dolist (e evs)
        (princ (format (concat "GCC|%s|%s|dur=%.2f|con=%.2f|live=%.2f|"
                               "nnc=%.2f|refs=%d|objs=%d|bytes=%.1f\n")
                       phase tag
                       (* 1000.0 (- (nth 1 e) (nth 0 e)))
                       (/ (nth 2 e) 1048576.0)
                       (/ (nth 3 e) 1048576.0)
                       (/ (nth 4 e) 1048576.0)
                       (/ drefs n) (/ dobjs n) (/ dbytes n 1048576.0)))))))

(defun gcc--roots-summary ()
  (let ((roots (igc--roots))
        (amb 0)
        (exact 0))
    (dolist (r roots)
      (if (eq (nth 1 r) 'ambig)
          (when (nth 3 r)
            (setq amb (+ amb (- (nth 3 r) (nth 2 r)))))
        (setq exact (1+ exact))))
    (princ (format "GCC|roots|n=%d|exact=%d|ambig-bytes=%d\n"
                   (length roots) exact amb))))

(defun gcc--phase-live ()
  "Vary the retained live set, big-vector garbage."
  (dolist (live '(0 8 16))
    (gcc--retain live)
    ;; Let the live set promote out of the young generation.
    (gcc--churn 32 'big)
    (gcc--sync)
    (gcc--churn 32 'big)
    (gcc--report (format "live%d" live) "big")
    (gcc--sync)
    (gcc--churn 32 'big)
    (gcc--report (format "live%d" live) "big")))

(defun gcc--phase-shape ()
  "Vary the garbage shape at a fixed 32 MB volume."
  (dolist (shape '(big mid small))
    (gcc--sync)
    (gcc--churn 32 shape)
    (gcc--report (format "shape-%s" shape) (symbol-name shape))))

(defun gcc--phase-json ()
  "Decode JSON until the young generation turns over, twice."
  (dolist (round '(warm 1 2))
    (gcc--sync)
    (gcc--churn-json 32)
    (gcc--report (format "json-%s" round) "plist")))

(defun gcc--phase-json-thread ()
  "Decode the same volume on a second Emacs thread.

This runs last historically: section 36 observed a full collection
after a joined thread aborting the process.  Section 103 could not
reproduce it on current HEAD (isolated repros and this full bench
both complete), so the ordering is no longer load-bearing."
  (gcc--sync)
  (let ((th (make-thread (lambda () (gcc--churn-json 32)) "churn-join")))
    (thread-join th))
  (gcc--report "json-thread-join" "plist")
  (gcc--sync)
  (let ((th (make-thread (lambda () (gcc--churn-json 32)) "churn-spin")))
    (while (thread-live-p th)
      (thread-yield)))
  (gcc--report "json-thread-yield" "plist"))

(defun gcc--deep (n fn)
  "Call FN under N nested frames."
  (if (= n 0)
      (funcall fn)
    (gcc--deep (1- n) fn)))

(defun gcc--phase-stack ()
  "Vary the depth of the stack at the time of the collection.
Warm the heap first so the first arm is not the post-collect spike."
  (setq max-lisp-eval-depth 4000)
  (gcc--churn-json 32)
  (dolist (depth '(0 300 900))
    (gcc--sync)
    (gcc--deep depth (lambda () (gcc--churn-json 16)))
    (gcc--report (format "stack-main-%d" depth) "plist")))

(defun gcc--phase-hwm ()
  "Test whether the stack high-water mark prices a collection.

MPS scans a thread root from the current stack pointer to the base, so
a thread that once went deep keeps a large root even after it returns.
Warm the heap first, so the post-reset transient of `gcc--phase-stack'
cannot be mistaken for the effect."
  (gcc--churn-json 32)
  (gcc--sync)
  (gcc--churn-json 16)
  (gcc--report "hwm-flat" "plist")
  (gcc--sync)
  (setq max-lisp-eval-depth 4000)
  (gcc--deep 800 (lambda () nil))
  (gcc--churn-json 16)
  (gcc--report "hwm-deep-returned" "plist")
  (gcc--sync)
  (gcc--deep 800 (lambda () (gcc--churn-json 16)))
  (gcc--report "hwm-deep-live" "plist"))

(defun gcc--phase-refs ()
  "Correlate one collection's duration with the work it scanned.

Each arm allocates only 8 MB, so most arms produce at most one
collection and the scan delta printed for it covers exactly that
collection.  The second half repeats the same arms right after a full
collection, where section 36.3 measured the slow transient."
  (gcc--churn-json 32)
  (dotimes (i 10)
    (gcc--sync)
    (gcc--churn-json 8)
    (gcc--report (format "refs-warm-%d" i) "plist"))
  (gcc--reset)
  (dotimes (i 6)
    (gcc--sync)
    (gcc--churn-json 8)
    (gcc--report (format "refs-cold-%d" i) "plist")))

(defun gcc--phase-globals ()
  "Test whether the global root graph prices every collection.

The symbol table is a root, so its size is scanned on every
collection regardless of how little garbage was made.  Intern and
decorate symbols after a warm baseline, so the difference is the
added root graph, not the allocation itself."
  (gcc--churn-json 32)
  (gcc--sync)
  (gcc--churn-json 16)
  (gcc--report "glob-base" "plist")
  (gcc--sync)
  (dotimes (i 20000)
    (let ((s (intern (format "gcc-sym-%d" i))))
      (setplist s (list 'gcc-a (format "value-%d" i)
                        'gcc-b (make-list 4 nil)))))
  (gcc--churn-json 16)
  (gcc--report "glob-sym20k" "plist")
  (gcc--sync)
  (dotimes (i 20000)
    (let ((s (intern (format "gcc-sym2-%d" i))))
      (put s 'gcc-a (make-list 10 nil))))
  (gcc--churn-json 16)
  (gcc--report "glob-sym40k" "plist"))

(defun gcc--main ()
  (gcc--roots-summary)
  (gcc--reset)
  (gcc--phase-live)
  (gcc--reset)
  (gcc--phase-shape)
  (gcc--reset)
  (gcc--phase-json)
  (gcc--reset)
  (gcc--phase-refs)
  (gcc--reset)
  (gcc--phase-stack)
  (gcc--reset)
  (gcc--phase-hwm)
  (gcc--reset)
  (gcc--phase-globals)
  (gcc--reset)
  (gcc--phase-json-thread)
  (princ "GCC|done\n"))

(gcc--main)

;;; gc_cost.el ends here
