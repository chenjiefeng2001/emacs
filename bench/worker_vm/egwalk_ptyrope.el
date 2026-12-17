;;; egwalk_ptyrope.el --- display reads under a real TTY frame -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 403 (M1 wiring, display group via PTY).
;; The section 378 display reads (xdisp char fetch, bidi
;; fetches) and the section 403 reads (word-wrap whitespace,
;; display_count_lines) only execute under a real display; in
;; batch they are unreachable by construction (section 402).
;; This bench runs a scripted `emacs -nw' session on a pseudo
;; terminal (script(1)) with the rope mirror pre-built, so the
;; rope arms run, and asserts environment-robust properties
;; instead of a brittle golden terminal hash:
;;   * the session completes and prints its marker;
;;   * two runs produce byte-identical terminal output
;;     (deterministic under the pty);
;;   * a session with one extra inserted character produces
;;     different output (the capture is content-sensitive,
;;     not just truncation);
;;   * the expected plain text appears in the stream.
;; The measured sha256 of the base session is printed for the
;; record (environment-dependent; not asserted).  Skips (passes)
;; when script(1) is missing.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defconst egr--pty-probe
  (concat
   ";;; probe -*- lexical-binding: t; -*-\n"
   "(setq word-wrap t)\n"
   "(insert \"hello pty world with several words to wrap\\n\"\n"
   "        \"second line with \" (string #xE9 #x20AC #x4E2D) \" wide chars\\n\"\n"
   "        (make-string 60 ?a) \" \" (make-string 60 ?b) \" tail\\n\")\n"
   "(insert (propertize \"STRETCH\" 'display '(space :width 8)) \"\\n\")\n"
   "(insert \"arabic: \" (string #x627 #x644 #x639 #x631) \"\\n\")\n"
   "(put-text-property 1 6 'invisible t)\n"
   "(put-text-property 20 24 'display \"REPL\")\n"
   "(let ((ov (make-overlay 30 32))) (overlay-put ov 'before-string \"[BS]\"))\n"
   "(crdt--rope-char-at 0)\n"
   "(goto-char (point-min))\n"
   "(recenter 1)\n"
   "(redisplay t)\n"
   "(goto-char (point-max))\n"
   "(redisplay t)\n"
   "(vertical-motion -2)\n"
   "(redisplay t)\n"
   "(pos-visible-in-window-p 10)\n"
   "(window-text-pixel-size nil (point-min) 30)\n"
   "(goto-char 5)\n"
   "(recenter 2)\n"
   "(redisplay t)\n"
   "(insert \"\nmore text here\n\")\n"
   "(redisplay t)\n"
   "(princ \"PTYPROBE-REDISPLAY-OK\\n\" #'external-debugging-output)\n"
   "(kill-emacs 0)\n"))

(if (not (executable-find "script"))
    (princ "CRDT|done|bad=0 (script(1) missing: skipped)\n")
  (let* ((dir (make-temp-file "egr-pty" t))
         (base (expand-file-name "base.el" dir))
         (extra (expand-file-name "extra.el" dir))
         (emacs (expand-file-name invocation-name invocation-directory))
         (old-term (getenv "TERM"))
         (run (lambda (probe)
                (with-temp-buffer
                  (setenv "TERM" "xterm-256color")
                  (call-process "script" nil (current-buffer) nil
                                "-qec"
                                (format "stty cols 80 rows 24; %s -nw -Q -l %s"
                                        emacs probe)
                                "/dev/null")
                  (prog1 (buffer-string)
                    (setenv "TERM" old-term))))))
    (with-temp-file base (insert egr--pty-probe))
    (with-temp-file extra
      (insert (replace-regexp-in-string
               "recenter 2"
               "recenter 2) (insert \"EXTRA\""
               egr--pty-probe)))
    (let ((a1 (funcall run base))
          (a2 (funcall run base))
          (b (funcall run extra)))
      (egr--check "ptyrope-marker" t
                  (and (string-match-p "PTYPROBE-REDISPLAY-OK" a1) t))
      (egr--check "ptyrope-deterministic" t (equal a1 a2))
      (egr--check "ptyrope-content-sensitive" t (not (equal a1 b)))
      ;; Terminal streams interleave SGR/positioning sequences with
      ;; the text: strip them (and CRs) before looking for the text.
      (let ((plain (replace-regexp-in-string
                    "\e\\[[0-9;]*[A-Za-z]\|\r" "" a1)))
        (egr--check "ptyrope-text-present" t
                    (and (string-match-p "wide chars" plain) t))
        ;; The display property replaced its run and the invisible
        ;; property hid the first word: both prove the scene went
        ;; through the real display engine.
        (egr--check "ptyrope-display-replaced" t
                    (and (string-match-p "REPL" plain) t))
        (egr--check "ptyrope-invisible-hidden" nil
                    (string-match-p "hello" plain)))
      (princ (format "CRDT|ptyrope|bytes=%d|sha=%s\n"
                     (length a1)
                     (substring (secure-hash 'sha256 a1) 0 16))))
    (delete-directory dir t)))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
