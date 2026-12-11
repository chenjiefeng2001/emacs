;;; scan_cost.el --- CPU cost of the chunk scanner, without any contention -*- lexical-binding: t; -*-
;;
;;   taskset -c 6 ./src/emacs -Q --batch -l bench/worker_vm/scan_cost.el
;;
;; Section 32's chunked arm reported scan times of 130-235 ms for a
;; 64 KB body.  Those numbers are wall time inside `egf--result-array',
;; which yields to the main thread, so they include lock waits.  This
;; bench measures the same scanner with no other thread alive: the cost
;; that actually has to fit into one UI frame.  It also times the whole
;; reply parse against parsing the same elements eight kilobytes at a
;; time, which is what the chunked arm pays in total.

(require 'cl-lib)

(defconst sct--chunk 8192)
(defconst sct--iter 100)

(defun sct--symbol (i)
  (list :name (format "function_%03d" i)
        :kind 12
        :detail "int"
        :range (list :start (list :line i :character 0)
                     :end (list :line i :character 60))
        :selectionRange (list :start (list :line i :character 11)
                              :end (list :line i :character 23))))

(defun sct--body (size)
  (json-serialize (list :jsonrpc "2.0" :id 1
                        :result (vconcat
                                 (cl-loop for i below (max 1 (/ size 200))
                                          collect (sct--symbol i))))
                  :null-object nil :false-object :json-false))

(defun sct--find-result ()
  (goto-char (point-min))
  (let ((found nil))
    (while (and (not found) (search-forward "\"result\":" nil t))
      (when (equal (buffer-substring-no-properties
                    (match-beginning 0) (match-end 0))
                   "\"result\":")
        (setq found t)))
    (when (and found
               (progn (skip-chars-forward " \t\r\n") (eq (char-after) ?\[)))
      (point))))

(defun sct--scan-regex ()
  "Copy of `egf--result-array', minus the yields."
  (let ((open (sct--find-result)))
    (when open
      (let ((depth 0) (commas nil) (close nil))
        (while (and (not close)
                    (re-search-forward
                     "\"\\(?:[^\"\\\\]\\|\\\\.\\)*\"\\|[][{},]" nil t))
          (let ((c (char-after (match-beginning 0))))
            (cond ((= c ?\") nil)
                  ((or (= c ?\[) (= c ?{)) (cl-incf depth))
                  ((or (= c ?\]) (= c ?}))
                   (cl-decf depth)
                   (when (and (= c ?\]) (zerop depth)) (setq close (point))))
                  ((= depth 1) (push (1- (point)) commas)))))
        (when close
          (list open close (nreverse commas)))))))

(defun sct--skip-string ()
  (forward-char 1)                     ; opening quote
  (let (done)
    (while (not done)
      (skip-chars-forward "^\"\\\\")
      (cond ((eq (char-after) ?\\) (forward-char 2))
            ((eq (char-after) ?\") (forward-char 1) (setq done t))
            (t (setq done t))))))

(defun sct--scan-skip ()
  "Same result as `sct--scan-regex', using C-level character skipping."
  (let ((open (sct--find-result)))
    (when open
      (let ((close nil) (commas nil) (depth 1))
        (goto-char (1+ open))
        (while (and (not close) (< (point) (point-max)))
          (skip-chars-forward "^\"][{}," nil)
          (let ((c (char-after)))
            (cond ((null c) (setq close nil))
                  ((= c ?\") (sct--skip-string))
                  ((or (= c ?\[) (= c ?{)) (cl-incf depth) (forward-char 1))
                  ((or (= c ?\]) (= c ?}))
                   (cl-decf depth) (forward-char 1)
                   (when (zerop depth) (setq close (point))))
                  (t (when (= depth 1) (push (point) commas))
                     (forward-char 1)))))
        (when close
          (list open close (nreverse commas)))))))

(defun sct--stats (times)
  (let* ((s (sort (copy-sequence times) #'<))
         (n (length s)))
    (list :n n
          :p50 (nth (floor (* n 0.5)) s)
          :p99 (nth (min (1- n) (floor (* n 0.99))) s)
          :max (car (last s)))))

(defun sct--report (tag st)
  (princ (format "SC|%s|n=%d|p50=%.3f|p99=%.3f|max=%.3f\n"
                 tag (plist-get st :n)
                 (plist-get st :p50) (plist-get st :p99)
                 (plist-get st :max))))

(defun sct--ranges (loc)
  "Group the array at LOC into (START . END) element runs <= sct--chunk."
  (let* ((open (nth 0 loc))
         (close (nth 1 loc))
         (commas (nth 2 loc))
         (starts (cons (1+ open) (mapcar #'1+ commas)))
         (ends (append commas (list (1- close))))
         (chunks nil) (cur nil))
    (cl-loop for s in starts for e in ends do
             (if (and cur (<= (- e (car cur)) sct--chunk))
                 (setcdr cur e)
               (when cur (push cur chunks))
               (setq cur (cons s e))))
    (when cur (push cur chunks))
    (nreverse chunks)))

(defun sct--chunk-texts (loc)
  (mapcar (lambda (ch)
            (concat "[" (buffer-substring-no-properties (car ch) (cdr ch)) "]"))
          (sct--ranges loc)))

(defun sct--timeit (fn)
  (let ((t0 (float-time)))
    (funcall fn)
    (* 1000.0 (- (float-time) t0))))

(let* ((size (string-to-number (or (getenv "SC_SIZE") "65536")))
       (body (sct--body size))
       (regex-times nil)
       (skip-times nil)
       (loc nil)
       (chunks nil)
       (whole nil)
       (split nil)
       (same nil)
       (c-times nil)
       (c-loc nil)
       (c-same nil))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert body)
    (dotimes (_ 3) (sct--scan-regex))
    (dotimes (_ sct--iter)
      (let ((t0 (float-time)))
        (setq loc (sct--scan-regex))
        (push (* 1000.0 (- (float-time) t0)) regex-times)))
    (dotimes (_ 3) (sct--scan-skip))
    (dotimes (_ sct--iter)
      (let ((t0 (float-time)))
        (let ((r (sct--scan-skip)))
          (unless (equal r loc) (setq same (list r loc))))
        (push (* 1000.0 (- (float-time) t0)) skip-times)))
    (setq chunks (sct--chunk-texts loc))
    ;; Whole-reply parse.
    (dotimes (_ 5)
      (goto-char (point-min))
      (json-parse-buffer :object-type 'plist
                         :null-object nil :false-object :json-false))
    (dotimes (_ sct--iter)
      (goto-char (point-min))
      (push (sct--timeit
             (lambda ()
               (json-parse-buffer :object-type 'plist
                                  :null-object nil :false-object :json-false)))
            whole))
    ;; Same elements, eight kilobytes at a time.
    (dotimes (_ 5)
      (dolist (c chunks)
        (json-parse-string c :object-type 'plist
                           :null-object nil :false-object :json-false)))
    (dotimes (_ sct--iter)
      (push (sct--timeit
             (lambda ()
               (dolist (c chunks)
                 (json-parse-string c :object-type 'plist
                                    :null-object nil :false-object :json-false))))
            split)))
  (princ (format "SC|body|want=%d|bytes=%d|commas=%d|chunks=%d\n"
                 size (length body) (length (nth 2 loc)) (length chunks)))
  (sct--report "scan-regex" (sct--stats regex-times))
  (sct--report "scan-skip" (sct--stats skip-times))
  (if same (princ "SC|scan-mismatch|yes\n") (princ "SC|scan-mismatch|no\n"))
  (when (fboundp 'json--split-result-array)
    (dotimes (_ 3) (json--split-result-array body sct--chunk))
    (dotimes (_ sct--iter)
      (push (sct--timeit
             (lambda () (setq c-loc (json--split-result-array
                                     body sct--chunk))))
            c-times))
    ;; C reports 0-based byte offsets; the buffer scanner reports
    ;; 1-based positions, so shift the C pairs by one.
    (setq c-same (equal (mapcar (lambda (ch) (cons (1+ (car ch)) (1+ (cdr ch))))
                                (nth 2 c-loc))
                        (sct--ranges loc)))
    (sct--report "scan-c" (sct--stats c-times))
    (princ (format "SC|scan-c-same|%s\n" (if c-same "yes" "no"))))
  (sct--report "parse-whole" (sct--stats whole))
  (sct--report "parse-split" (sct--stats split)))
(princ "SCAN COST done\n")

;;; scan_cost.el ends here
