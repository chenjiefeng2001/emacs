;;; egwalk_semindex.el --- incremental symbol index prototype -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 396 (section 85.2 first slice),
;; extended in section 398 with damage propagation.
;; A lightweight definition/reference index over a
;; buffer, maintained incrementally: entries are
;; (POS KIND . SYMBOL) in position order, where KIND
;; is `def' (symbol right after a def* head on its
;; line) or `ref'.  Strings and comments are skipped
;; via syntax-ppss; the corpus runs in
;; emacs-lisp-mode (syntax semantics are
;; mode-dependent).
;;
;; Per line the indexer also keeps the parse state
;; ((IN-STRING . IN-COMMENT)) at line start.  An edit
;; of any shape updates the index by:
;;   1. rescanning from the edited line forward,
;;   2. comparing each new line state with the old
;;      state of the corresponding line (line-number
;;      shift accounted for),
;;   3. stopping at the first equal state -- the tail
;;      provably parses identically from there,
;;   4. dropping entries in the affected window,
;;      shifting the tail by the byte delta, rescanning
;;      and merging.
;; Invariant after every edit: index and states equal
;; a from-scratch rebuild exactly.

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
        ;; syntax-ppss runs parse-partial-sexp, which moves point
        ;; (and may clobber match data): capture both first.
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

;;;; Line states for damage propagation.

(defun sem--linestart (n)
  "Start position of 0-based line N."
  (save-excursion
    (goto-char (point-min))
    (forward-line n)
    (point)))

(defun sem--state-at (pos)
  "Parse state relevant to token classification at POS."
  (let ((p (syntax-ppss pos)))
    (cons (and (nth 3 p) t) (nth 4 p))))

(defun sem--states ()
  "State at every line start, in line order."
  (let ((res nil) (i 0) (n (line-number-at-pos (point-max))))
    (while (< i n)
      (push (sem--state-at (sem--linestart i)) res)
      (setq i (1+ i)))
    (nreverse res)))

(defun sem--update (entries states rbeg b shift delta)
  "Incremental update.  RBEG: start of the first affected line (old
coordinates).  B: 0-based
first old line known untouched by the edit.  SHIFT: newline-count
change.  DELTA: byte-length change.  Return (ENTRIES . STATES).
State matching only starts once the scanned new line corresponds to
an old line at or after B: inside the edited window a coincidental
state match would stop the rescan over text that actually differs."
  (let* ((pt-end (point))
         (n-old (length states))
         (n-new (line-number-at-pos (point-max)))
         ;; RBEG is the line start captured in OLD coordinates before
         ;; the edit: recomputing it afterwards from a line number can
         ;; drift when the edit shifts lines.
         (a (1- (line-number-at-pos rbeg)))
         (i a)
         (new-states nil)
         (matched nil)
         (w-new nil))
    ;; Rescan lines until the parse state matches the old state of
    ;; the corresponding (shifted) line: the tail cannot differ.
    (while (and (not matched) (< i n-new))
      (let* ((ls (sem--linestart i))
             (st (sem--state-at ls))
             (old-i (- i shift)))
        ;; A line-start state is unaffected by edits inside its line
        ;; (the state is taken at the line start), so matching is only
        ;; sound once the line starts at or after the new edit end.
        (if (and (>= ls pt-end)
                 (>= old-i b) (< old-i n-old)
                 (equal st (nth old-i states)))
            (setq matched t)
          (push st new-states)
          (setq i (1+ i)))))
    (setq w-new (if matched (sem--linestart i) (point-max)))
    (let* ((w-old (- w-new delta))
           (before (cl-remove-if (lambda (e) (>= (car e) rbeg)) entries))
           (after (cl-remove-if (lambda (e) (< (car e) w-old)) entries))
           (shifted (mapcar (lambda (e) (cons (+ (car e) delta) (cdr e)))
                            after))
           (fresh (sem--scan rbeg w-new))
           (new-tail (if matched (nthcdr (- i shift) states) nil)))
      (cons (sort (append before (append fresh shifted))
                  (lambda (x y) (< (car x) (car y))))
            (append (butlast states (- n-old a))
                    (nreverse new-states)
                    new-tail)))))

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
  (let* ((t0 (float-time))
         (entries (sem--full (point-min) (point-max)))
         (states (sem--states))
         (full-ms (* 1000 (- (float-time) t0)))
         (defs (cl-count-if (lambda (e) (eq (cadr e) 'def)) entries))
         (refs (cl-count-if (lambda (e) (eq (cadr e) 'ref)) entries))
         (upd-total 0.0)
         (edits 0)
         (ok t)
         (ok-states t))

    (egr--check "semindex-defs" sem--n-functions defs)
    (egr--check "semindex-refs-nonzero" t (> refs defs))
    ;; Comment mention (aux-0 inside a comment) must be skipped.
    (egr--check "semindex-comment-skipped" nil
                (cl-find-if (lambda (e)
                              (and (< (car e) 40)
                                   (eq (cddr e) (intern "aux-0"))))
                            entries))

    ;; Random edits of any shape: damage propagation keeps the
    ;; tail exact.  Undo is the one exception: it can change text
    ;; anywhere, so the prototype resets to a full rebuild after an
    ;; undo (documented limitation -- an undo-aware indexer would
    ;; map undo entries back to their edit windows).
    (random "semindex398")
    (dotimes (_ 60)
      (let* ((n-before (line-number-at-pos (point-max)))
             (pos (1+ (random (max 1 (- (point-max) 1)))))
             (action (random 4)))
        (if (= action 3)
            (progn
              (goto-char pos)
              (condition-case nil (undo) (error nil))
              (setq entries (sem--full (point-min) (point-max))
                    states (sem--states)))
          (let* ((del-len (if (zerop action)
                             0
                           (min (if (= action 1) 12 7)
                                (- (point-max) pos))))
                 (ins-text (pcase action
                             (0 (if (zerop (random 2))
                                    "abc(fn-9 (aux-2)) "
                                  "(defun zz-1 (y)\n  \"quote here\"\n  y)\n"))
                             (1 nil)
                             (2 (if (zerop (random 2))
                                    "\"unterminated" ";; c\n"))))
                 (old-end (+ pos del-len))
                 ;; Line window in OLD coordinates, pre-edit.
                 (rbeg (save-excursion
                         (goto-char pos) (line-beginning-position)))
                 (b (let ((l0 (1- (line-number-at-pos old-end))))
                      (+ l0 (if (= old-end
                                   (save-excursion
                                     (goto-char old-end)
                                     (line-beginning-position)))
                                0 1)))))
            (goto-char pos)
            (when (> del-len 0)
              (delete-region pos old-end))
            (when ins-text
              (insert ins-text))
            (let* ((shift (- (line-number-at-pos (point-max)) n-before))
                   (delta (- (point) old-end))
                   (t1 (float-time))
                   (res (sem--update entries states rbeg b shift delta)))
              (setq entries (car res) states (cdr res))
              (setq upd-total (+ upd-total (- (float-time) t1))))))
        (setq edits (1+ edits))
        ;; Invariant: incremental == from scratch (both structures).
        (unless (equal entries (sem--full (point-min) (point-max)))
          (setq ok nil))
        (unless (equal states (sem--states))
          (setq ok-states nil))))

    (egr--check "semindex-incremental-eq-full" t ok)
    (egr--check "semindex-states-eq-full" t ok-states)
    (princ (format "CRDT|semindex|lines=%d|entries=%d|defs=%d|refs=%d|full-ms=%.1f|upd-ms=%.2f\n"
                   (line-number-at-pos (point-max))
                   (length entries) defs refs full-ms
                   (/ upd-total edits)))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
