;;; egwalk_warmsnap.el --- warm workspace dump/restore prototype -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 384 (section 84.2 prototype).
;; pdumper already mmaps a dumped Emacs image; the
;; question here is whether a *warm session state*
;; (loaded features, user data) can be dumped at
;; runtime and restored in a fresh process.  A child
;; Emacs builds warm state and dumps it
;; (dump-emacs-portable exits the process, so both
;; ends run as subprocesses); a second child starts
;; with --dump-file and asserts the state came back.
;; Informational: dump size/time and restore
;; startup time.  Also recorded: the CRDT snapshot
;; pseudovector (PVEC_BUFFER_SNAPSHOT) is rejected
;; by pdumper today ("unsupported object type"),
;; so a warm snapshot of CRDT state needs a dump
;; handler for that pvec -- the concrete next step.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(let* ((emacs (expand-file-name invocation-name invocation-directory))
       (dir (make-temp-file "egr-warmsnap" t))
       (dump (expand-file-name "warm.dump" dir))
       (gen (expand-file-name "gen.el" dir))
       (chk (expand-file-name "check.el" dir))
       (gen-bad (expand-file-name "gen-bad.el" dir))
       (dump-bad (expand-file-name "warm-bad.dump" dir))
       (t0 (float-time))
       dump-rc restore-rc)

  ;; Child 1: warm state (feature + data), dump, exit.
  (with-temp-file gen
    (insert ";;; -*- lexical-binding: t; -*-\n"
            "(require 'cl-lib)\n"
            "(defvar warm--payload\n"
            "  (mapcar (lambda (i) (cons i (* i i)))\n"
            "          (number-sequence 1 20000)))\n"
            "(dump-emacs-portable " (prin1-to-string dump) ")\n"))
  (setq dump-rc (call-process emacs nil nil nil "-Q" "--batch" "-l" gen))
  (let ((dump-time (- (float-time) t0)))
    (egr--check "warmsnap-dump-rc" 0 dump-rc)
    (egr--check "warmsnap-dump-exists" t (file-exists-p dump))
    (princ (format "CRDT|warmsnap|dump-ms=%.0f|dump-bytes=%d\n"
                   (* 1000 dump-time)
                   (if (file-exists-p dump) (file-attribute-size
                                             (file-attributes dump)) 0))))

  ;; Child 2: restore the dump, assert the warm state.
  (with-temp-file chk
    (insert ";;; -*- lexical-binding: t; -*-\n"
            "(princ (format \"payload=%d cl-lib=%S\\n\"\n"
            "               (length warm--payload)\n"
            "               (featurep 'cl-lib)))\n"))
  (let ((t1 (float-time))
        (out (generate-new-buffer " warmsnap-out")))
    (setq restore-rc (call-process emacs nil out nil
                                   "--dump-file" dump "--batch" "-l" chk))
    (let ((text (with-current-buffer out (buffer-string))))
      (egr--check "warmsnap-restore-rc" 0 restore-rc)
      (egr--check "warmsnap-restore-state" "payload=20000 cl-lib=t\n" text)
      (princ (format "CRDT|warmsnap|restore-ms=%.0f\n"
                     (* 1000 (- (float-time) t1)))))
    (kill-buffer out))

  ;; Child 3: dumping a buffer snapshot must still be rejected;
  ;; if a pdumper handler is ever added this check fails loudly
  ;; and should be updated (the dump would succeed and exit
  ;; without printing the REJECTED line).
  (with-temp-file gen-bad
    (insert ";;; -*- lexical-binding: t; -*-\n"
            "(defvar warm--snap nil)\n"
            "(with-temp-buffer\n"
            "  (insert \"snapshot payload\")\n"
            "  (setq warm--snap (buffer-snapshot)))\n"
            "(condition-case e\n"
            "    (dump-emacs-portable " (prin1-to-string dump-bad) ")\n"
            "  (error (princ (format \"REJECTED %s\\n\"\n"
            "                         (error-message-string e)))))\n"))
  (let ((out (generate-new-buffer " warmsnap-bad")))
    (call-process emacs nil out nil "-Q" "--batch" "-l" gen-bad)
    (egr--check "warmsnap-snapshot-rejected" t
                (with-current-buffer out
                  (and (string-match-p "unsupported object type"
                                       (buffer-string))
                       t)))
    (kill-buffer out))

  (delete-directory dir t))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
