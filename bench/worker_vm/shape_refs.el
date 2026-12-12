;; Section 40 follow-up: does the per-collection reference count
;; depend on the shape of the decoded value?
;;
;; `jsonrpc--json-read' decodes objects to plists and arrays to
;; vectors.  A plist member is two conses, an alist member one cons,
;; a hash table is one table.  If the 1.2M references per collection
;; are the young graph's edges, the shape should move that number.
;;
;; Run: EBP_N (default 6000), EBP_DOC (4.9 KB like section 37).

(require 'json)

(defvar ebp--doc
  (let ((items nil))
    (dotimes (i 40)
      (push (format "{\"k%d\":{\"name\":\"symbol-%d\",\"kind\":%d,\"detail\":\"%s\"}}"
                    i i (+ i 5) (make-string 60 ?d))
            items))
    (concat "[" (mapconcat #'identity (nreverse items) ",") "]")))

(defvar ebp--n (string-to-number (or (getenv "EBP_N") "6000")))

(defvar ebp--samples nil)
(defvar ebp--state nil)

(defun ebp--poll ()
  (let* ((s (igc--scan-totals))
         (st ebp--state)
         (d (- (aref s 0) (aref st 0))))
    (when (> d 0)
      (push (vector d (- (aref s 1) (aref st 1))
                    (- (aref s 2) (aref st 2)))
            ebp--samples)
      (setq ebp--state s))))

(defun ebp--run (tag objtype arraytype)
  (setq ebp--samples nil
        ebp--state (igc--scan-totals))
  (let ((t0 (float-time)))
    (dotimes (_ ebp--n)
      (json-parse-string ebp--doc
                         :object-type objtype
                         :array-type arraytype
                         :null-object nil
                         :false-object :json-false)
      (ebp--poll))
    (let* ((refs (sort (mapcar (lambda (v) (aref v 0)) ebp--samples) #'<))
           (objs (sort (mapcar (lambda (v) (aref v 1)) ebp--samples) #'<))
           (bytes (sort (mapcar (lambda (v) (aref v 2)) ebp--samples) #'<))
           ;; Total condemned bytes over the last 64 events, divided by
           ;; their number, to compare with the scanned bytes above.
           (ev (cdr (igc--gc-events)))
           (nev (length ev))
           (con (cl-loop for e in ev sum (nth 2 e))))
      (princ (format (concat "EBP|%s|n=%d|colls=%d|dur=%.0f|"
                             "refs-min=%d|refs-p50=%d|refs-max=%d|"
                             "objs-p50=%d|bytes-p50=%d|con-evt=%.1f\n")
                     tag ebp--n (length refs)
                     (* 1000.0 (- (float-time) t0))
                     (if refs (car refs) 0)
                     (if refs (nth (/ (length refs) 2) refs) 0)
                     (if refs (car (last refs)) 0)
                     (if objs (nth (/ (length objs) 2) objs) 0)
                     (if bytes (nth (/ (length bytes) 2) bytes) 0)
                     (if (> nev 0) (/ con nev 1048576.0) 0.0))))))

(ebp--run "plist-vector" 'plist 'array)
(ebp--run "alist-vector" 'alist 'array)
(ebp--run "hash-vector" 'hash-table 'array)
(ebp--run "plist-list" 'plist 'list)
(ebp--run "alist-list" 'alist 'list)
(princ "EBP_DONE\n")
