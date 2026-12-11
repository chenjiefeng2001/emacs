;;; parse_cost.el --- what does a slow JSON parse spend its time on? -*- lexical-binding: t; -*-
;;
;;   PC_ARM=plain taskset -c 4 ./src/emacs -Q --batch \
;;     -l bench/worker_vm/parse_cost.el
;;
;; Section 30 showed that a 1 ms MPS pause target removes the 16-28 ms
;; gap from an idle loop and from the frame-and-forward prototype, but
;; barely moves the eglot burst tail.  The burst tail is inside one
;; `json-parse-buffer' call.  This bench asks what makes a single parse
;; slow: page faults from newly committed arena pages, or the parse
;; itself.
;;
;; Each iteration records, around one 69 KB documentSymbol-shaped
;; parse, the wall time, the minor-fault delta from /proc/self/stat and
;; the `committed' delta from `igc-info'.  The slowest 5% are reported
;; separately so a correlation is visible even when the median is flat.
;;
;; Arms (PC_ARM, one per fresh process):
;;
;;   plain       -- no change
;;   pause1      -- MPS pause target 1 ms
;;   warm        -- touch 64 MB, drop it, collect, then measure
;;
;; `warm' is the control the first version of this bench got wrong: it
;; held the 64 MB string live, which both kept the pages from being
;; reused and perturbed marking, so it measured a different machine
;; rather than "already committed pages".  Here the pages are touched
;; and then released, so a slow parse that is really page-fault driven
;; should disappear; if it does not, the cost is inside the parser.
;;
;; Three fresh processes per arm, pinned with taskset -c 4.

(require 'cl-lib)

(defvar pc--payload nil)
(defvar pc--keep nil
  "Scratch pointer for the warm-up allocation; never stays live.")
(defvar pc--stat-buffer nil)
(defvar pc--times nil)
(defvar pc--faults nil)
(defvar pc--commits nil)

(defun pc--symbol (i)
  (list :name (format "function_%03d" i)
        :kind 12
        :detail "int"
        :range (list :start (list :line i :character 0)
                     :end (list :line i :character 60))
        :selectionRange (list :start (list :line i :character 11)
                              :end (list :line i :character 23))))

(defun pc--build-payload ()
  (json-serialize (vconcat (cl-loop for i below 320 collect (pc--symbol i)))
                  :null-object nil :false-object :json-false))

(defun pc--minflt ()
  "Return this process's minor fault count from /proc/self/stat."
  (unless (buffer-live-p pc--stat-buffer)
    (setq pc--stat-buffer (get-buffer-create " *pc-stat*")))
  (with-current-buffer pc--stat-buffer
    (erase-buffer)
    (insert-file-contents-literally "/proc/self/stat")
    (goto-char (point-min))
    (let ((fields (split-string (buffer-substring-no-properties
                                 (point-min) (point-max))
                                " " t)))
      (string-to-number (nth 9 fields)))))

(defun pc--committed ()
  (let ((entry (assoc "committed" (igc-info))))
    (and entry (nth 2 entry))))

(defun pc--spare ()
  "Committed-but-free arena memory, from `igc-info'."
  (let ((entry (assoc "spare-committed" (igc-info))))
    (and entry (nth 2 entry))))

(defun pc--parse ()
  (with-temp-buffer
    (insert pc--payload)
    (goto-char (point-min))
    (json-parse-buffer :object-type 'plist
                       :null-object nil
                       :false-object :json-false)))

(defun pc--percentile (sorted p)
  (nth (min (1- (length sorted)) (floor (* (length sorted) p))) sorted))

(defun pc--mean (xs)
  (if xs (/ (cl-reduce #'+ xs) (length xs)) 0.0))

(defun pc--corr (xs ys)
  (let* ((n (length xs))
         (mx (pc--mean xs))
         (my (pc--mean ys))
         (num (cl-reduce #'+ (cl-mapcar (lambda (x y) (* (- x mx) (- y my)))
                                        xs ys)))
         (dx (sqrt (cl-reduce #'+ (mapcar (lambda (x) (* (- x mx) (- x mx))) xs))))
         (dy (sqrt (cl-reduce #'+ (mapcar (lambda (y) (* (- y my) (- y my))) ys)))))
    (if (or (zerop dx) (zerop dy)) 0.0 (/ num (* dx dy)))))

(defun pc--report (arm)
  (let* ((times (nreverse pc--times))
         (faults (nreverse pc--faults))
         (commits (nreverse pc--commits))
         (sorted (sort (copy-sequence times) #'<))
         (n (length sorted))
         (cut (nth (max 0 (- n (max 1 (/ n 20)))) sorted))
         (slow-f (cl-loop for tt in times for ff in faults
                          when (>= tt cut) collect ff))
         (fast-f (cl-loop for tt in times for ff in faults
                          when (< tt cut) collect ff))
         (slow-c (cl-loop for tt in times for cc in commits
                          when (>= tt cut) collect cc))
         (fast-c (cl-loop for tt in times for cc in commits
                          when (< tt cut) collect cc)))
    (princ (format "PC|%s|parse|n=%d|p50=%.2f|p99=%.2f|max=%.2f|slow-cut=%.2f\n"
                   arm n
                   (pc--percentile sorted 0.5)
                   (pc--percentile sorted 0.99)
                   (car (last sorted))
                   cut))
    (princ (format "PC|%s|fault|p99=%d|max=%d|slow-mean=%.1f|fast-mean=%.1f|corr=%.3f\n"
                   arm
                   (pc--percentile (sort (copy-sequence faults) #'<) 0.99)
                   (apply #'max faults)
                   (pc--mean slow-f) (pc--mean fast-f)
                   (pc--corr times faults)))
    (princ (format "PC|%s|commit|p99=%d|max=%d|slow-mean=%.1f|fast-mean=%.1f|corr=%.3f\n"
                   arm
                   (pc--percentile (sort (copy-sequence commits) #'<) 0.99)
                   (apply #'max commits)
                   (pc--mean slow-c) (pc--mean fast-c)
                   (pc--corr times commits)))))

(defun pc--run (arm n)
  (setq pc--times nil pc--faults nil pc--commits nil)
  (let ((start (pc--committed))
        (spare (pc--spare)))
    (dotimes (_ 50)
      (pc--parse))
    (dotimes (_ n)
      (let ((f0 (pc--minflt))
            (c0 (pc--committed))
            (t0 (float-time)))
        (pc--parse)
        (let ((ms (* 1000 (- (float-time) t0)))
              (f1 (pc--minflt))
              (c1 (pc--committed)))
          (push ms pc--times)
          (push (- f1 f0) pc--faults)
          (push (- c1 c0) pc--commits))))
    (princ (format "PC|%s|window|start=%d|now=%d|delta=%d|spare-start=%d|spare-now=%d\n"
                   arm start (pc--committed)
                   (- (pc--committed) start)
                   spare (pc--spare))))
  (pc--report arm))

(setq pc--payload (pc--build-payload))
(princ (format "PC|payload|bytes=%d\n" (length pc--payload)))

(let ((arm (or (getenv "PC_ARM") "plain")))
  (cond ((equal arm "pause1")
         (igc--set-pause-time 0.001))
        ((equal arm "warm")
         ;; Touch 64 MB so the arena has to commit it, then drop it and
         ;; collect.  If the pages stay committed, the parse loop should
         ;; stop faulting; if the collector returns them, this arm is
         ;; indistinguishable from `plain', which is itself the answer.
         (setq pc--keep (make-string (* 64 1024 1024) ?x))
         (setq pc--keep nil)
         (garbage-collect))
        ((equal arm "plain") nil)
        (t (error "Unknown PC_ARM %s" arm)))
  (pc--run arm (string-to-number (or (getenv "PC_N") "200")))
  (princ "PARSE COST done\n"))

;;; parse_cost.el ends here
