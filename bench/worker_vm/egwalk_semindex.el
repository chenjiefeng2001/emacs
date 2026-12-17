;;; egwalk_semindex.el --- incremental symbol index prototype -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 396 (section 85.2 first slice).
;; A lightweight definition/reference index over a
;; buffer, maintained incrementally: entries are
;; (POS KIND . SYMBOL) in position order, where KIND
;; is `def' (symbol right after a def* head, on the
;; same line) or `ref'.  A change [BEG OLD-END)
;; with length delta:
;;   1. drop entries inside [BEG, OLD-END),
;;   2. shift later entries by delta,
;;   3. rescan the new text and merge.
;; Strings and comments are skipped via
;; syntax-ppss.  The invariant checked after every
;; edit batch: the incremental index equals a
;; from-scratch rebuild exactly.  Latency of the
;; full build and of single-edit updates is printed,
;; as is an MPS memory-info delta around the build
;; (informational, coarse).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defconst sem--head-re
  "(?\\(?:cl-\\)?def\\(?:un\\|var\\|const\\|macro\\|custom\\|class\\|method\\|subst\\|alias\\)\\s-*$")

(defun sem--scan (from to)
  "Scan [FROM,TO) of the current buffer; return sorted entries."
  (let ((res nil))
    (save-excursion
      (goto-char from)
      (while (re-search-forward "\\_<\\([[:alpha:]][[:alnum:]_-]*\\)\\_>" to t)
        ;; syntax-ppss runs parse-partial-sexp, which moves point (and
        ;; may clobber match data): capture both first and restore.
        (let ((pos (match-beginning 1))
              (sym (match-string-no-properties 1)))
          (save-excursion
            (goto-char pos)
            (let* ((ppss (syntax-ppss pos))
                   (prefix (buffer-substring-no-properties
                            (line-beginning-position) pos)))
              (unless (or (nth 3 ppss) (nth 4 ppss))
                (let ((kind (if (string-match-p sem--head-re prefix)
                                'def 'ref)))
                  (push (cons pos (cons kind (intern sym))) res))))))))
    (sort res (lambda (a b) (< (car a) (car b))))))

(defun sem--full (beg end)
  "Rebuild the index over [BEG,END)."
  (sem--scan beg end))

(defun sem--update (entries rbeg rold delta)
  "Incremental update of ENTRIES for a change of DELTA bytes whose
affected old range is the lines [RBEG, ROLD) (captured BEFORE the
edit: old coordinates cannot be reconstructed afterwards).  The
rescan window [RBEG, ROLD+DELTA) is aligned with the shifted tail so
rescanned text and shifted entries neither overlap nor leave a gap."
  (let* ((rnew (min (point-max) (max rbeg (+ rold delta))))
         (before (cl-remove-if (lambda (e) (>= (car e) rbeg)) entries))
         (after (cl-remove-if (lambda (e) (< (car e) rold)) entries))
         (shifted (mapcar (lambda (e) (cons (+ (car e) delta) (cdr e))) after))
         (fresh (sem--scan rbeg rnew)))
    (sort (append before (append fresh shifted))
          (lambda (a b) (< (car a) (car b))))))

;;;; Text corpus.

(defconst sem--n-functions 200)

(defun sem--gen-text ()
  (let ((parts nil))
    (dotimes (i sem--n-functions)
      (push (format ";; helper %d comment mentions aux-%d\n" i i) parts)
      (push (format "(defun fn-%d (x)\n  \"Doc for fn-%d referencing fn-%d.\"\n  (let ((aux-%d (fn-%d x)))\n    (aux-%d + x)))\n\n"
                    i i (mod (1+ i) sem--n-functions) i
                    (mod (1+ i) sem--n-functions) i)
            parts))
    (apply #'concat (nreverse parts))))

;;;; Checks.

(with-temp-buffer
  (insert (sem--gen-text))
  ;; Lisp syntax semantics (; comments, " strings) are mode-dependent.
  (emacs-lisp-mode)
  (setq buffer-undo-list nil)
  (let* ((mem0 (memory-info))
         (t0 (float-time))
         (entries (sem--full (point-min) (point-max)))
         (full-ms (* 1000 (- (float-time) t0)))
         (mem1 (memory-info))
         (defs (cl-count-if (lambda (e) (eq (cadr e) 'def)) entries))
         (refs (cl-count-if (lambda (e) (eq (cadr e) 'ref)) entries))
         (upd-total 0.0)
         (edits 0)
         (ok t))

    (egr--check "semindex-defs" sem--n-functions defs)
    (egr--check "semindex-refs-nonzero" t (> refs defs))
    ;; Comment mention (aux-N inside a comment) must be skipped:
    ;; the first text line is a comment.
    (egr--check "semindex-comment-skipped" nil
                (cl-find-if (lambda (e)
                              (and (< (car e) 40)
                                   (eq (cddr e) (intern "aux-0"))))
                            entries))

    ;; Incremental edits: whole-line insert/delete only, so the
    ;; string/comment parse context of the tail cannot change (a
    ;; context-changing partial edit would need damage propagation
    ;; to the end of the buffer -- the documented next step).
    (random "semindex396")
    (dotimes (_ 60)
      (let* ((nlines (line-number-at-pos (point-max)))
             (line (1+ (random nlines)))
             (pos (save-excursion
                    (goto-char (point-min))
                    (forward-line (1- line))
                    (point)))
             (line-end (save-excursion
                         (goto-char pos)
                         (forward-line 1)
                         (point)))
             (old-end pos)
             (action (random 3)))
        ;; Line window in OLD coordinates, captured before the edit.
        (let ((rbeg pos) (rold line-end))
          (goto-char pos)
          (pcase action
            (0 (insert "(fn-3 (aux-7))\n"))
            (1 (insert ";; note fn-5 extra comment\n"))
            (2 (if (< pos line-end)
                   (progn (delete-region pos line-end)
                          (setq old-end line-end))
                 (goto-char (point-max)))))
          (let ((t1 (float-time)))
            (setq entries (sem--update entries rbeg rold (- (point) old-end)))
            (setq upd-total (+ upd-total (- (float-time) t1)))))
        (setq edits (1+ edits))
        ;; Invariant: incremental == from scratch.
        (unless (equal entries (sem--full (point-min) (point-max)))
          (setq ok nil))))

    (egr--check "semindex-incremental-eq-full" t ok)
    (princ (format "CRDT|semindex|lines=%d|entries=%d|defs=%d|refs=%d|full-ms=%.1f|upd-ms=%.2f|mem-total-delta=%S|mem-free-delta=%S\n"
                   (line-number-at-pos (point-max))
                   (length entries) defs refs full-ms
                   (/ upd-total edits)
                   (- (nth 0 mem1) (nth 0 mem0))
                   (- (nth 1 mem1) (nth 1 mem0))))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
