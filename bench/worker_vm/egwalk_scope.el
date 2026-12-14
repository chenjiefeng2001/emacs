;;; egwalk_scope.el --- structured concurrency, capability sandbox  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 84.  Three contracts prototyped in
;; Elisp over the section 82 workspace primitives:
;; 1. Structured task scopes: child tasks (real threads)
;;    bound to a scope tree; cancelling the root stops
;;    descendants cooperatively at chunk checkpoints; no
;;    orphan keeps running after join; nothing publishes.
;; 2. Capability masks per worker context: a gate checked
;;    before buffer/process/net/write operations; denials
;;    signal.  Elisp discipline only -- no C enforcement.
;; 3. Native-module patch contract: untrusted patches are
;;    validated (shape, bounds, ordering, budget) before
;;    application; malformed/over-budget patches rejected
;;    with the branch byte-identical.  No Wasm/process
;;    isolation is implemented in this environment.

(require 'cl-lib)

(defvar egr--bad 0)
(defvar egr--files (string-to-number (or (getenv "CRDT_FILES") "8")))
(defvar egr--lines (string-to-number (or (getenv "CRDT_LINES") "200")))

(define-error 'ws-cap-denied "Capability denied")
;; Section 137: ws-cancelled is signaled, not thrown --
;; condition-case never catches `throw' (no-catch), so the
;; section 84 workers actually died by no-catch error,
;; which happened to satisfy the no-orphan assertions.
(define-error 'ws-cancelled "Scope cancelled")

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun ws--count-occ (text needle)
  (let ((n 0) (pos 0) (re (regexp-quote needle)))
    (while (string-match re text pos)
      (setq n (1+ n) pos (match-end 0)))
    n))

(defun ws--rename-hunks (text from to)
  (let ((acc nil) (pos 0) (re (regexp-quote from)))
    (while (string-match re text pos)
      (push (vector (match-beginning 0) (match-end 0) to) acc)
      (setq pos (match-end 0)))
    (nreverse acc)))

(defun ws--apply-hunks (snap hunks)
  (let ((s snap) (delta 0))
    (dolist (h hunks s)
      (setq s (buffer-snapshot-replace s (+ (aref h 0) delta)
                                       (+ (aref h 1) delta) (aref h 2)))
      (setq delta (+ delta (length (aref h 2)) (- (aref h 0) (aref h 1)))))))

;; ---------- 1. structured scopes with cascading cancel ----------
;; Scope vector: [CANCEL-CELL PARENT-SCOPE CHILD-THREADS]
(defun ws--scope-new (parent)
  (vector (cons nil nil) parent nil))

(defun ws--scope-cancelled-p (scope)
  (or (car (aref scope 0))
      (and (aref scope 1) (ws--scope-cancelled-p (aref scope 1)))))

(defun ws--scope-task (scope fn)
  (let ((th (make-thread
             (lambda ()
               (condition-case nil
                   (funcall fn scope)
                 (ws-cancelled nil))))))
    (aset scope 2 (cons th (aref scope 2)))
    th))

(defun ws--scope-cancel (scope)
  (setcar (aref scope 0) t))

;; ---------- 2. capability gate ----------
(defun ws--cap-require (ctx cap who)
  (unless (cdr (assq cap ctx))
    (signal 'ws-cap-denied (list who cap)))
  t)

;; ---------- 3. module patch validation ----------
(defun ws--validate-patch (text hunks budget)
  "Return t if HUNKS are well-formed against TEXT within BUDGET, else a reason."
  (cond
   ((> (length hunks) budget) 'budget)
   (t (let ((prev-end 0) (ok t) (reason nil))
        (dolist (h hunks)
          (cond
           ((not (and (vectorp h) (= (length h) 3))) (setq ok nil reason 'shape))
           ((not (and (integerp (aref h 0)) (integerp (aref h 1))
                      (stringp (aref h 2)))) (setq ok nil reason 'shape))
           ((not (and (<= 0 (aref h 0)) (<= (aref h 0) (aref h 1))
                      (<= (aref h 1) (length text)))) (setq ok nil reason 'bounds))
           ((< (aref h 0) prev-end) (setq ok nil reason 'order))
           (t (setq prev-end (aref h 1)))))
        (or ok reason)))))

(defun ws--apply-patch-to-string (text hunks)
  (let ((out "") (pos 0))
    (dolist (h hunks)
      (setq out (concat out (substring text pos (aref h 0)) (aref h 2))
            pos (aref h 1)))
    (concat out (substring text pos))))

(defun ws--timing ()
  (let* ((nfiles egr--files)
         (bufs (make-vector nfiles nil))
         (bases (make-vector nfiles nil)))
    (dotimes (f nfiles)
      (let ((buf (get-buffer-create (format "scope-file-%d" f))))
        (with-current-buffer buf
          (erase-buffer)
          (dotimes (i egr--lines)
            (insert (if (zerop (mod i 10))
                        (format "static int helper_%d(void) { return old_func_name(%d); }\n" i i)
                      (format "/* file %d filler line %d */\n" f i))))
          (setq buffer-undo-list nil))
        (aset bufs f buf)
        (aset bases f (buffer-snapshot buf))))
    ;; ---- capability gate table ----
    (let ((ctxs
           (list (cons 'agent-ai '((buffer-read . t) (branch-write . t)
                                   (process-spawn . nil) (net . nil)
                                   (file-write . nil)))
                 (cons 'ext-readonly '((buffer-read . t) (branch-write . nil)
                                       (process-spawn . nil) (net . nil)
                                       (file-write . nil)))
                 (cons 'trusted '((buffer-read . t) (branch-write . t)
                                  (process-spawn . t) (net . t)
                                  (file-write . t))))))
      (cl-labels ((try (who cap)
                    (condition-case nil
                        (progn (ws--cap-require (cdr (assoc who ctxs)) cap who)
                               'allowed)
                      (ws-cap-denied 'denied))))
        (egr--check "cap-agent-spawn" 'denied (try 'agent-ai 'process-spawn))
        (egr--check "cap-agent-net" 'denied (try 'agent-ai 'net))
        (egr--check "cap-agent-write-file" 'denied (try 'agent-ai 'file-write))
        (egr--check "cap-agent-branch" 'allowed (try 'agent-ai 'branch-write))
        (egr--check "cap-ext-branch" 'denied (try 'ext-readonly 'branch-write))
        (egr--check "cap-ext-read" 'allowed (try 'ext-readonly 'buffer-read))
        (egr--check "cap-trusted-all" 'allowed (try 'trusted 'net))
        (princ (format "CRDT|scope-capabilities|bad=%d\n" egr--bad))))
    ;; ---- structured scopes: root cancel stops descendants ----
    (let* ((root (ws--scope-new nil))
           (child (ws--scope-new root))
           (progress (make-vector 2 0)) ; [root-scope work, child-scope work]
           (branches (make-vector nfiles nil))
           (threads nil))
      (dotimes (f nfiles)
        (aset branches f (buffer-snapshot-fork (aref bases f))))
      (dotimes (f nfiles)
        (let* ((idx f)
               (scope (if (evenp f) root child))
               (slot (if (evenp f) 0 1)))
          (push (ws--scope-task
                 scope
                 (lambda (sc)
                   (let* ((tx (buffer-snapshot-text (aref branches idx)))
                          (hunks (ws--rename-hunks tx "old_func_name"
                                                    "new_func_name"))
                          (snap (aref branches idx)))
                     (dolist (h hunks)
                       (when (ws--scope-cancelled-p sc)
                         (signal 'ws-cancelled nil))
                       (setq snap (ws--apply-hunks snap (list h)))
                       (aset branches idx snap)
                       (aset progress slot (1+ (aref progress slot)))
                       (sleep-for 0.002)
                       (thread-yield)))))
                threads)))
      (sleep-for 0.01)
      (ws--scope-cancel root)
      (dolist (th threads) (thread-join th))
      (let ((p1 (copy-sequence progress)))
        (sleep-for 0.05)
        (egr--check "scope-no-orphan-work" p1 progress)
        (egr--check "scope-no-live-threads" nil
                    (cl-some #'thread-live-p threads))
        (dotimes (f nfiles)
          (egr--check (format "scope-base-intact-%d" f) t
                      (equal (buffer-snapshot-text (aref bases f))
                             (with-current-buffer (aref bufs f)
                               (buffer-string)))))
        (princ (format "CRDT|scope-cancel|root-work=%d|child-work=%d|threads=%d|bad=%d\n"
                       (aref progress 0) (aref progress 1)
                       (length threads) egr--bad))))
    ;; ---- module patch contract ----
    (let* ((snap (buffer-snapshot-fork (aref bases 0)))
           (text (buffer-snapshot-text snap))
           (good (ws--rename-hunks text "old_func_name" "patched_func"))
           (before text))
      (egr--check "patch-good-valid" t
                  (eq t (ws--validate-patch text good 100)))
      (let ((applied (ws--apply-hunks snap good)))
        (egr--check "patch-good-text"
                    (ws--apply-patch-to-string text good)
                    (buffer-snapshot-text applied)))
      (dolist (bad (list (list (vector 0 (1+ (length text)) "x"))
                         (list (vector 5 3 "x"))
                         (list (vector 0 5 "a") (vector 3 9 "b"))
                         (list (vector 0 5 42))
                         (list "not-a-vector")))
        (let ((verdict (ws--validate-patch text bad 100)))
          (egr--check "patch-bad-rejected" t (not (eq verdict t)))
          (egr--check "patch-bad-unchanged" before
                      (buffer-snapshot-text snap))))
      (egr--check "patch-budget" 'budget
                  (ws--validate-patch text good 2))
      (princ (format "CRDT|scope-patch|bad=%d\n" egr--bad)))
    (princ (format "CRDT|done|bad=%d\n" egr--bad))))

(ws--timing)
