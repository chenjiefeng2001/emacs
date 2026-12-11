;;; eglot_bench.el --- real clangd requests through eglot/jsonrpc. -*- lexical-binding: t; -*-
;;
;; Run under the worker build, with clangd on PATH:
;;
;;   ./src/emacs -Q --batch -L lisp/progmodes -l bench/worker_vm/eglot_bench.el
;;
;; The fixture is a small C file with a struct and 240 functions, so
;; completion and documentSymbol produce payloads that are not trivial.
;; The benchmark reports wall time for real `eglot--request' calls and
;; a CPU profile of the completion loop.  It does not use the test
;; fixture helpers, so it can run outside ERT.

(require 'eglot)
(require 'profiler)
(require 'cl-lib)
(require 'subr-x)

(defvar eb--times nil)

(defun eb--record (tag us)
  (push us eb--times)
  (princ (format "EGLOT|%s|us=%.1f\n" tag us)))

(defun eb--report-times (tag times)
  (let ((sorted (sort (copy-sequence times) #'<)))
    (princ (format "EGLOT|%s|n=%d|min=%.1f|median=%.1f|max=%.1f|total=%.1f\n"
                   tag (length sorted)
                   (nth 0 sorted)
                   (nth (/ (length sorted) 2) sorted)
                   (nth (1- (length sorted)) sorted)
                   (cl-loop for x in sorted sum x)))))

(defun eb--write-fixture (file)
  (with-temp-file file
    (insert "struct big {\n")
    (dotimes (i 60)
      (insert (format "  int member_%02d;\n" i)))
    (insert "};\n\n")
    (dotimes (i 240)
      (insert (format
               "static int function_%03d(int a, int b) { return a * %d + b; }\n"
               i (+ i 1))))
    (insert "\nint main(void) {\n"
            "  struct big value;\n"
            "  int total = value.member_;\n"
            "  return total;\n"
            "}\n")))

(defun eb--request (server method params)
  (let ((t0 (float-time)))
    (prog1 (eglot--request server method params)
      (eb--record method (/ (- (float-time) t0) 1e-6)))))

(defun eb--completion-params ()
  (list :textDocument (eglot--TextDocumentIdentifier)
        :position (eglot--pos-to-lsp-position)))

(defun eb--profile-top (tag limit)
  "Print the top LIMIT calltree nodes of the last CPU profile as TAG."
  (let* ((tree (profiler-calltree-build
                (profiler-profile-log (profiler-cpu-profile))))
         (nodes nil))
    (profiler-calltree-walk
     tree
     (lambda (node)
       (unless (eq (profiler-calltree-entry node) t)
         (push node nodes))))
    (setq nodes (sort nodes (lambda (a b)
                              (> (profiler-calltree-count a)
                                 (profiler-calltree-count b)))))
    (princ (format "EGLOT|%s|begin|top=%d\n" tag limit))
    (dolist (node (seq-take nodes limit))
      (princ (format "EGLOT|%s|depth=%d|count=%d|pct=%s|entry=%s\n"
                     tag
                     (profiler-calltree-depth node)
                     (profiler-calltree-count node)
                     (profiler-calltree-count-percent node)
                     (let ((e (profiler-calltree-entry node)))
                       (truncate-string-to-width
                        (if (functionp e) (prin1-to-string e)
                          (format "%s" e))
                        70 nil nil "...")))))
    (princ (format "EGLOT|%s|end\n" tag))))

(defun eb--serialize (object)
  "Serialize OBJECT back to JSON text, or nil on failure."
  (condition-case e
      (json-serialize object :null-object nil :false-object :json-false)
    (error
     (princ (format "EGLOT|serialize-error|%S\n" e))
     nil)))

(defun eb--set-logging (server on)
  "Turn the JSONRPC events log for SERVER ON or off, clearing it when on."
  (setf (slot-value server '-events-buffer-config)
        (if on '(:size 2000000 :format full) '(:size 0 :format full)))
  (when on
    (with-current-buffer (jsonrpc-events-buffer server)
      (let ((inhibit-read-only t))
        (erase-buffer)))))

(defun eb--time-parse (tag payload n)
  "Parse PAYLOAD N times and report the per-iteration cost as TAG."
  (when payload
    (let ((t0 (float-time)))
      (dotimes (_ n)
        (with-temp-buffer
          (insert payload)
          (goto-char (point-min))
          (json-parse-buffer :object-type 'plist
                             :null-object nil
                             :false-object :json-false)))
      (princ (format "EGLOT|%s|bytes=%d|n=%d|us_per_iter=%.1f\n"
                     tag (length payload) n
                     (/ (* (- (float-time) t0) 1e6) n))))))

(defun eb--doc-symbol-params ()
  (list :textDocument (eglot--TextDocumentIdentifier)))

(defun eb--console-size (object)
  (condition-case nil
      (length (json-serialize object :null-object nil
                              :false-object :json-false))
    (error -1)))

(let* ((dir (file-name-as-directory (make-temp-file "eglot-bench-" t)))
       (file (expand-file-name "main.c" dir))
       (default-directory dir))
  (make-directory (expand-file-name ".git" dir))
  (eb--write-fixture file)
  (with-current-buffer (find-file-noselect file)
    (let* ((server (progn
                     (setq-local eglot-sync-connect t
                                 eglot-connect-timeout 30)
                     (apply #'eglot--connect (eglot--guess-contact))))
           (ts0 (float-time)))
      (princ (format "EGLOT|connect|ms=%.1f|project=%s\n"
                     (* 1000 (- (float-time) ts0))
                     (eglot--project server)))
      ;; Warm up: first completion waits for clangd's first parsing pass.
      (goto-char (point-min))
      (search-forward "value.member_")
      (let ((warm (eb--completion-params)))
        (eb--request server :textDocument/completion warm)
        (eb--request server :textDocument/completion warm))
      ;; Repeated completion on the same prefix.  JSONRPC logs every
      ;; message into *EGLOT ... events* on the receiving side, so the
      ;; same loop runs once with logging on and once with it off.  The
      ;; log is cleared between rounds so buffer growth and GC pressure
      ;; do not drift between the two arms.
      (dotimes (round 6)
        (eb--set-logging server t)
        (setq eb--times nil)
        (dotimes (_ 30)
          (eb--request server :textDocument/completion
                       (eb--completion-params)))
        (eb--report-times (format "completion-log-%d" round) eb--times)
        (eb--set-logging server nil)
        (setq eb--times nil)
        (dotimes (_ 30)
          (eb--request server :textDocument/completion
                       (eb--completion-params)))
        (eb--report-times (format "completion-nolog-%d" round) eb--times))
      (eb--set-logging server t)
      (princ (format "EGLOT|completion|json_bytes=%d\n"
                     (eb--console-size
                      (eb--request server :textDocument/completion
                                   (eb--completion-params)))))
      ;; Document symbols: a large response independent of position.  A
      ;; 67KB payload is where the events log hurts most, so pair it too.
      (dotimes (round 4)
        (eb--set-logging server t)
        (setq eb--times nil)
        (dotimes (_ 10)
          (eb--request server :textDocument/documentSymbol
                       (eb--doc-symbol-params)))
        (eb--report-times (format "documentSymbol-log-%d" round) eb--times)
        (eb--set-logging server nil)
        (setq eb--times nil)
        (dotimes (_ 10)
          (eb--request server :textDocument/documentSymbol
                       (eb--doc-symbol-params)))
        (eb--report-times (format "documentSymbol-nolog-%d" round) eb--times))
      (eb--set-logging server t)
      (princ (format "EGLOT|documentSymbol|json_bytes=%d\n"
                     (eb--console-size
                      (eb--request server :textDocument/documentSymbol
                                   (eb--doc-symbol-params)))))
      ;; Hover on a known function.
      (goto-char (point-min))
      (search-forward "function_007(")
      (goto-char (1- (point)))
      (setq eb--times nil)
      (dotimes (_ 10)
        (eb--request server :textDocument/hover
                     (list :textDocument (eglot--TextDocumentIdentifier)
                           :position (eglot--pos-to-lsp-position))))
      (eb--report-times "hover" eb--times)
      ;; Profile the steady-state completion loop, logging first, then
      ;; with the events buffer disabled.  The difference is the
      ;; JSONRPC logging cost, all of it on the UI thread.
      (goto-char (point-min))
      (search-forward "value.member_")
      (eb--set-logging server t)
      (profiler-start 'cpu)
      (dotimes (_ 60)
        (eglot--request server :textDocument/completion
                        (eb--completion-params)))
      (profiler-stop)
      (eb--profile-top "profile" 30)
      (eb--set-logging server nil)
      (profiler-start 'cpu)
      (dotimes (_ 60)
        (eglot--request server :textDocument/completion
                        (eb--completion-params)))
      (profiler-stop)
      (eb--profile-top "profile-nolog" 20)
      ;; Decode cost on the real payloads: JSON parsing is native code,
      ;; so the Lisp profiler does not attribute it; time it directly.
      (let* ((completion (eglot--request
                          server :textDocument/completion
                          (eb--completion-params)))
             (symbols (eglot--request
                       server :textDocument/documentSymbol
                       (eb--doc-symbol-params)))
             (cpayload (eb--serialize completion))
             (dpayload (eb--serialize symbols)))
        (eb--time-parse "parse-completion" cpayload 200)
        (eb--time-parse "parse-documentSymbol" dpayload 50))
      (eglot-shutdown server nil 3)
      (accept-process-output nil 1)))
  (delete-directory dir t))
(princ "EGLOT BENCH done\n")
