;;; egwalk_warmsnap.el --- warm workspace dump/restore prototype -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 384 (section 84.2 prototype),
;; extended in section 388: pdumper now dumps CRDT
;; buffer snapshots (PVEC_BUFFER_SNAPSHOT), so the warm
;; state includes live snapshot objects.  A child Emacs
;; builds warm state (feature + data + two snapshots and
;; a fork) and dumps it (dump-emacs-portable exits the
;; process, so both ends run as subprocesses); a second
;; child starts with --dump-file and the parent compares
;; its printed state against the expected list:
;; identity, text, substring, diff, fork, counts,
;; replace branch and anchored hunks all work after
;; restore.  Informational: dump size/time and restore
;; startup time.
;;
;; Known after restore: the snapshot's source buffer object
;; exists but is not live (buffers are not restored), so
;; buffer-snapshot-valid-p is nil; the text API does not
;; depend on the live buffer.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defconst egr--warmsnap-expected
  (list 20000 t t t t
        (concat "alpha " (string #xE9) " beta\ngamma\n")
        (concat "alpha " (string #xE9) " beta\ngamma\ndelta "
                (string #x20AC) "\n")
        (concat (string #xE9) " be")
        (vector 19 19 (concat "delta " (string #x20AC) "\n"))
        (concat "alpha " (string #xE9) " beta\ngamma\ndelta "
                (string #x20AC) "\n")
        27 30 3 t
        t nil
        (list (concat "alpha XXbeta\ngamma\n")
              (list (vector 6 8 "XX"))
              (concat "alpha " (string #xE9) " beta\ngamma\n"))
        nil))

(let* ((emacs (expand-file-name invocation-name invocation-directory))
       (dir (make-temp-file "egr-warmsnap" t))
       (dump (expand-file-name "warm.dump" dir))
       (gen (expand-file-name "gen.el" dir))
       (chk (expand-file-name "check.el" dir))
       (t0 (float-time))
       dump-rc restore-rc)

  ;; Child 1: warm state (feature, data, CRDT snapshots), dump, exit.
  (with-temp-file gen
    (insert ";;; -*- lexical-binding: t; -*-\n"
            "(require 'cl-lib)\n"
            "(defvar warm--payload\n"
            "  (mapcar (lambda (i) (cons i (* i i)))\n"
            "          (number-sequence 1 20000)))\n"
            "(defvar warm--s1 nil)\n"
            "(defvar warm--s2 nil)\n"
            "(defvar warm--sf nil)\n"
            "(with-temp-buffer\n"
            "  (insert \"alpha " (string #xE9) " beta\\ngamma\\n\")\n"
            "  (setq warm--s1 (buffer-snapshot))\n"
            "  (goto-char (point-max))\n"
            "  (insert \"delta " (string #x20AC) "\\n\")\n"
            "  (setq warm--s2 (buffer-snapshot))\n"
            "  (setq warm--sf (buffer-snapshot-fork warm--s2)))\n"
            "(dump-emacs-portable " (prin1-to-string dump) ")\n"))
  (setq dump-rc (call-process emacs nil nil nil "-Q" "--batch" "-l" gen))
  (let ((dump-time (- (float-time) t0)))
    (egr--check "warmsnap-dump-rc" 0 dump-rc)
    (egr--check "warmsnap-dump-exists" t (file-exists-p dump))
    (princ (format "CRDT|warmsnap|dump-ms=%.0f|dump-bytes=%d\n"
                   (* 1000 dump-time)
                   (if (file-exists-p dump) (file-attribute-size
                                             (file-attributes dump)) 0))))

  ;; Child 2: restore the dump, print warm state.
  (with-temp-file chk
    (insert ";;; -*- lexical-binding: t; -*-\n"
            "(let ((b (buffer-snapshot-buffer warm--s1)))\n"
            "  (princ (prin1-to-string\n"
            "          (list\n"
            "           (length warm--payload)\n"
            "           (featurep 'cl-lib)\n"
            "           (buffer-snapshot-p warm--s1)\n"
            "           (buffer-snapshot-p warm--s2)\n"
            "           (buffer-snapshot-p warm--sf)\n"
            "           (buffer-snapshot-text warm--s1)\n"
            "           (buffer-snapshot-text warm--s2)\n"
            "           (buffer-snapshot-substring warm--s2 6 10)\n"
            "           (buffer-snapshot-diff warm--s1 warm--s2)\n"
            "           (buffer-snapshot-text warm--sf)\n"
            "           (buffer-snapshot-chars warm--s2)\n"
            "           (buffer-snapshot-bytes warm--s2)\n"
            "           (buffer-snapshot-newlines warm--s2)\n"
            "           (buffer-snapshot-multibyte warm--s2)\n"
            "           (bufferp b)\n"
            "           (buffer-live-p b)\n"
            "           (let ((s3 (buffer-snapshot-replace warm--s1 6 8 \"XX\")))\n"
            "             (list (buffer-snapshot-text s3)\n"
            "                   (buffer-snapshot-diff-hunks warm--s1 s3)\n"
            "                   (buffer-snapshot-text warm--s1)))\n"
            "           (buffer-snapshot-valid-p warm--s2)))))\n"))
  (let ((t1 (float-time))
        (out (generate-new-buffer " warmsnap-out")))
    (setq restore-rc (call-process emacs nil out nil
                                   "--dump-file" dump "--batch" "-l" chk))
    (let* ((text (with-current-buffer out (buffer-string)))
           (actual (car (read-from-string text))))
      (egr--check "warmsnap-restore-rc" 0 restore-rc)
      (dotimes (i (max (length actual) (length egr--warmsnap-expected)))
        (unless (equal (nth i actual) (nth i egr--warmsnap-expected))
          (princ (format "CRDT|DBG|%d|actual=%S|expected=%S\n"
                         i (nth i actual) (nth i egr--warmsnap-expected)))))
      (egr--check "warmsnap-restore-state"
                  egr--warmsnap-expected actual)
      (princ (format "CRDT|warmsnap|restore-ms=%.0f\n"
                     (* 1000 (- (float-time) t1)))))
    (kill-buffer out))

  (delete-directory dir t))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
