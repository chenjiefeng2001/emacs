;;; egwalk_rxfuzz.el --- mirror vs gap differential fuzz for searches -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 470.  For each random (text, pattern) pair the
;; same sequence of searches runs twice in fresh temporary buffers:
;; once with the rope mirror current (the engine's rope input mode)
;; and once in a buffer that never built one (the two-segment path).
;; Every recorded result -- search positions, match data, looking-at
;; verdicts, backward searches, narrowed states -- must be identical.
;; A failure prints both sequences for the first differing case.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s|%S|%S\n" name expected actual))))

(random "rxfuzz470")

(defvar rxf--atoms '("a" "b" "c" "é" "λ" "." "[ab]" "[^a]"
                     "[[:alpha:]]" "\\w" "\\s-" "\\W" "x" "\\b"))
(defvar rxf--chars (string-to-list "abcéλ \n"))

(defun rxf--atom () (nth (random (length rxf--atoms)) rxf--atoms))
(defun rxf--piece ()
  (let ((a (rxf--atom)))
    (pcase (random 5)
      (0 a) (1 (concat a "*")) (2 (concat a "+"))
      (3 (concat a "?")) (4 (concat a "\\{1,3\\}")))))
(defun rxf--branch ()
  (apply #'concat (cl-loop repeat (1+ (random 4)) collect (rxf--piece))))
(defun rxf--rx ()
  (concat (if (zerop (random 5)) "^" "")
          (let ((b (rxf--branch)))
            (if (zerop (random 3)) b (concat "\\(" b "\\)")))
          (if (zerop (random 5)) "$" "")))
(defun rxf--text ()
  (apply #'string
         (cl-loop repeat (random 40)
                  collect (nth (random (length rxf--chars)) rxf--chars))))

(defun rxf--md ()
  "Match data as positions (markers compare by identity otherwise)."
  (let ((md (match-data)))
    (mapcar (lambda (m) (if m (marker-position m) nil)) md)))

(defun rxf--run (text pat mirror)
  "Run the search sequence on TEXT with PAT; MIRROR non-nil builds the rope."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (when mirror
      (buffer-snapshot))
    (let (out)
      ;; forward search from several points
      (dolist (start (list (point-min)
                          (1+ (/ (buffer-size) 2))
                          (point-max)))
        (goto-char start)
        (push (list 'fwd start
                    (condition-case e
                        (let ((r (re-search-forward pat nil t)))
                          (list r (when r (rxf--md))
                                (when r (buffer-substring-no-properties
                                         (match-beginning 0) (match-end 0)))))
                      (error (list 'error (error-message-string e)))))
              out))
      ;; backward search
      (goto-char (point-max))
      (push (list 'bwd
                  (condition-case e
                      (let ((r (re-search-backward pat nil t)))
                        (list r (when r (rxf--md))))
                    (error (list 'error (error-message-string e)))))
            out)
      ;; looking-at at a few points
      (dolist (pt (list (point-min)
                        (1+ (/ (buffer-size) 2))
                        (point-max)))
        (goto-char pt)
        (push (list 'la pt
                    (condition-case e
                        (let ((r (looking-at pat)))
                          (list r (when r (rxf--md))))
                      (error (list 'error (error-message-string e)))))
              out))
      ;; narrowed: search inside a restriction
      (when (> (buffer-size) 4)
        (narrow-to-region 2 (- (point-max) 1))
        (goto-char (point-min))
        (push (list 'narrow
                    (condition-case e
                        (let ((r (re-search-forward pat nil t)))
                          (list r (when r (rxf--md))))
                      (error (list 'error (error-message-string e)))))
              out)
        (widen))
      (nreverse out))))

(let ((cases 0))
  (dotimes (_ 300)
    (let* ((text (rxf--text))
           (pat (rxf--rx))
           (rope (rxf--run text pat t))
           (gap (rxf--run text pat nil)))
      (setq cases (1+ cases))
      (egr--check (format "rxfuzz-%s-%S" pat text) gap rope)))
  (princ (format "CRDT|fuzz|cases=%d\n" cases)))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
