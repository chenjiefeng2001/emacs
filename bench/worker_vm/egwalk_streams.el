;;; egwalk_streams.el --- structured OS stream pilot  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 393 (section 85.3 pilot).
;; Compiler output is the single pilot for typed
;; structured streams: instead of scraping the PTY
;; text with a regexp (the legacy path, kept), the
;; child's diagnostics are consumed as structured
;; records (gcc -fdiagnostics-format=json parsed
;; into (LINE COL KIND) objects).  Both channels are
;; compared for equality; when the structured
;; channel is unavailable or unparsable the legacy
;; regexp path is the fallback.  Records are then
;; bound to section 383 scene anchors of the source
;; file: byte offset from (line, column), node
;; roundtrip, and the anchored char equals the
;; source char at that column.  PTY capture is kept
;; for the legacy path so the comparison covers a
;; real terminal stream, not just a pipe.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defconst str--dir (make-temp-file "egr-streams" t))
(defconst str--src (expand-file-name "t393.c" str--dir))

(with-temp-file str--src
  (insert "int main (void)\n"
          "{\n"
          "  int x = \"str\";\n"
          "  undeclared_fn (x);\n"
          "  return 0;\n"
          "}\n"))

;;;; Channels.

(defun str--run-pty (command)
  "Run COMMAND on a PTY; return the captured text."
  (let ((buf (generate-new-buffer " *stream-pty*")))
    (let ((proc (make-process :name "stream-pty" :buffer buf :noquery t
                              :connection-type 'pty :command command)))
      (while (process-live-p proc)
        (accept-process-output proc 0.1)))
    (prog1 (with-current-buffer buf (buffer-string))
      (kill-buffer buf))))

(defun str--run-pipe (command)
  "Run COMMAND on a pipe; return stdout+stderr text."
  (with-temp-buffer
    (apply #'call-process (car command) nil (current-buffer) nil
           (cdr command))
    (buffer-string)))

;;;; Typed decoders.

(defun str--decode-json (raw)
  "Structured channel: gcc JSON diagnostics -> (LINE COL KIND) list.
Signals if RAW is not JSON (caller falls back)."
  (let* ((diags (json-parse-string raw :object-type 'alist
                                  :array-type 'list))
         (res nil))
    (dolist (d diags)
      (let* ((kind (alist-get 'kind d))
             (loc (car (alist-get 'locations d)))
             (caret (alist-get 'caret loc)))
        (push (list (alist-get 'line caret)
                    (alist-get 'column caret)
                    (intern kind))
              res)))
    (nreverse res)))

(defun str--decode-regex (raw)
  "Legacy channel: gcc text diagnostics -> (LINE COL KIND) list."
  (let ((res nil) (pos 0))
    (while (string-match
            "^\\(?:[A-Za-z]:\\)?[^:\n]+:\\([0-9]+\\):\\([0-9]+\\): \
\\(warning\\|error\\):" raw pos)
      (push (list (string-to-number (match-string 1 raw))
                  (string-to-number (match-string 2 raw))
                  (intern (match-string 3 raw)))
            res)
      (setq pos (match-end 0)))
    (nreverse res)))

(defun str--decode (raw channel)
  "Decode RAW via CHANNEL, falling back to the regexp path."
  (if (eq channel 'json)
      (condition-case nil
          (str--decode-json raw)
        (error (str--decode-regex raw)))
    (str--decode-regex raw)))

;;;; Scene anchors (section 383 contract, local helper).

(defun str--scene-rows (text)
  "Vector of (START-BYTE LEN-BYTE LINE) for TEXT."
  (let ((rows nil) (start 0) (pos 0) (n (length text)))
    (while (< pos n)
      (let* ((eol (or (string-match "\n" text pos) n))
             (line (substring text pos eol)))
        (push (list start (string-bytes line) line) rows)
        (setq start (+ start (string-bytes line) 1)
              pos (1+ eol))))
    (vconcat (nreverse rows))))

(defun str--anchor (rows line col)
  "Byte offset of 1-based LINE/COL in ROWS, or nil."
  (when (and (<= 1 line) (<= line (length rows)))
    (let* ((row (aref rows (1- line)))
           (start (nth 0 row))
           (len (nth 1 row)))
      (when (<= 1 col (1+ len))
        (+ start (1- col))))))

;;;; Checks.

(let* ((json-raw (str--run-pipe
                  (list "gcc" "-fdiagnostics-format=json"
                        "-fdiagnostics-color=never" "-c" str--src
                        "-o" (expand-file-name "t393.o" str--dir))))
       (pty-raw (str--run-pty
                 (list "gcc" "-fdiagnostics-color=never" "-c" str--src
                       "-o" (expand-file-name "t393.o" str--dir))))
       (structured (str--decode json-raw 'json))
       (legacy (str--decode pty-raw 'regex))
       (source (with-temp-buffer
                 (insert-file-contents str--src)
                 (buffer-substring-no-properties (point-min) (point-max))))
       (rows (str--scene-rows source)))

  ;; Typed records, not strings.
  (egr--check "streams-typed" t (and (consp structured)
                                     (listp (car structured))
                                     (integerp (car (car structured)))))

  ;; Both channels report the same diagnostics (line col kind).
  (egr--check "streams-channels-equal" legacy structured)

  ;; Fallback: JSON channel on PTY text falls back to the regexp.
  (egr--check "streams-fallback" legacy (str--decode pty-raw 'json))

  ;; Anchoring: each record maps into the source scene.
  (dolist (rec structured)
    (pcase-let ((`(,line ,col ,kind) rec))
      (let ((byte (str--anchor rows line col)))
        (egr--check (format "streams-anchor-%d-%d" line col)
                    t (and byte (>= byte 0)))
        (when byte
          ;; byte-to-position is buffer-relative: evaluate in a
          ;; buffer holding the source text.
          (egr--check (format "streams-anchor-char-%d-%d" line col)
                      (aref source byte)
                      (with-temp-buffer
                        (insert source)
                        (char-after (byte-to-position (1+ byte)))))))))

  ;; Monotone: diagnostics sorted by line/col map to increasing bytes.
  (let ((sorted (sort (copy-sequence structured)
                      (lambda (a b)
                        (or (< (car a) (car b))
                            (and (= (car a) (car b))
                                 (< (cadr a) (cadr b)))))))
        (prev -1)
        (ok t))
    (dolist (rec sorted)
      (let ((byte (str--anchor rows (car rec) (cadr rec))))
        (when (or (not byte) (< byte prev))
          (setq ok nil))
        (setq prev (or byte prev))))
    (egr--check "streams-monotone" t ok)))

(delete-directory str--dir t)

(princ (format "CRDT|done|bad=%d\n" egr--bad))
