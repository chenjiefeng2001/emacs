;;; decode_paths.el --- cost of the candidate decode paths -*- lexical-binding: t; -*-
;;
;;   taskset -c 4 ./src/emacs -Q --batch -l bench/worker_vm/decode_paths.el
;;
;; Section 31 showed that one 67 KB `json-parse-buffer' is the longest
;; uninterruptible lock hold in the frame-and-forward path, and that its
;; tail is allocation, not byte walking.  This bench compares the ways a
;; decoded message could reach the UI thread, on the same payload:
;;
;;   buffer   -- with-temp-buffer + insert + json-parse-buffer (section 31)
;;   string   -- json-parse-string on the body string directly
;;   prin1    -- prin1-to-string of the parsed object (helper -> wire cost)
;;   read     -- read of that prin1 text (wire -> UI object cost)
;;   rt       -- prin1 + read, i.e. what an out-of-process decoder costs
;;               on the UI thread if it ships Lisp text
;;
;; DP_N iterations per arm (default 100), three fresh processes.

(require 'cl-lib)

(defvar dp--body nil)
(defvar dp--prin1 nil)
(defvar dp--times nil)

(defun dp--symbol (i)
  (list :name (format "function_%03d" i)
        :kind 12
        :detail "int"
        :range (list :start (list :line i :character 0)
                     :end (list :line i :character 60))
        :selectionRange (list :start (list :line i :character 11)
                              :end (list :line i :character 23))))

(defun dp--build-body ()
  (json-serialize (list :jsonrpc "2.0"
                        :id 1
                        :result (vconcat (cl-loop for i below 320
                                                  collect (dp--symbol i))))
                  :null-object nil :false-object :json-false))

(defun dp--parse-buffer ()
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert dp--body)
    (goto-char (point-min))
    (json-parse-buffer :object-type 'plist
                       :null-object nil :false-object :json-false)))

(defun dp--parse-string ()
  (json-parse-string dp--body :object-type 'plist
                     :null-object nil :false-object :json-false))

(defun dp--read ()
  (read dp--prin1))

(defun dp--percentile (sorted p)
  (nth (min (1- (length sorted)) (floor (* (length sorted) p))) sorted))

(defun dp--report (arm)
  (let* ((sorted (sort (copy-sequence dp--times) #'<))
         (n (length sorted)))
    (princ (format "DP|%s|n=%d|p50=%.3f|p99=%.3f|max=%.3f|sum=%.1f\n"
                   arm n
                   (dp--percentile sorted 0.5)
                   (dp--percentile sorted 0.99)
                   (car (last sorted))
                   (cl-reduce #'+ sorted)))))

(defun dp--measure (arm fn n)
  (setq dp--times nil)
  (dotimes (_ 20) (funcall fn))
  (dotimes (_ n)
    (let ((t0 (float-time)))
      (funcall fn)
      (push (* 1000.0 (- (float-time) t0)) dp--times)))
  (dp--report arm))

(setq dp--body (dp--build-body))
(setq dp--prin1 (prin1-to-string (dp--parse-string)))
(princ (format "DP|payload|bytes=%d|prin1=%d\n"
               (length dp--body) (length dp--prin1)))

(let ((pause (getenv "DP_PAUSE")))
  (when (and pause (not (equal pause "")) (fboundp 'igc--set-pause-time))
    (igc--set-pause-time (string-to-number pause))
    (princ (format "DP|pause|seconds=%s\n" pause))))

(let ((n (string-to-number (or (getenv "DP_N") "100"))))
  (dp--measure "buffer" #'dp--parse-buffer n)
  (dp--measure "string" #'dp--parse-string n)
  (dp--measure "prin1" (lambda () (prin1-to-string (dp--parse-string))) n)
  (dp--measure "read" #'dp--read n)
  (dp--measure "rt" (lambda () (read (prin1-to-string (dp--parse-string)))) n))

(princ "DECODE PATHS done\n")

;;; decode_paths.el ends here
