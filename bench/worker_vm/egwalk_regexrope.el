;;; egwalk_regexrope.el --- regex workload baseline -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 428.  The regex-engine workload used for the
;; scan instrumentation, kept as a correctness baseline: results of
;; representative regex shapes over a multibyte corpus with the gap at
;; two positions (middle and buffer start).  The instrumentation built
;; for the measurement was temporary and reverted (section 422
;; discipline); this bench pins the match results, which any future
;; rope-backed regex path must reproduce exactly.
;;
;; Shapes: parenthesized patterns force the regex engine (plain
;; literals go through Boyer-Moore instead), plus no-fastmap star,
;; backtracking dot-star (hit and miss), forced long-span greedy
;; matches, multibyte groups, word boundaries, backward search,
;; looking-at and string-match.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun p428text ()
  (let ((parts nil))
    (dotimes (i 1500)
      (push (format
             "(defun fn-%d (x) \"doc %d %s\"\n  (let ((y (fn-%d x))) (+ y %d)))\n;; comment %d\n"
             i i (string #xE9 #x20AC #x4E2D) (mod (1+ i) 1500) i i)
            parts))
    (apply #'concat (nreverse parts))))

(with-temp-buffer
  (insert (p428text))
  (dolist (gap-position (list (/ (point-max) 2) (point-min)))
    (goto-char gap-position)
    (let ((tag (format "@%d" gap-position)))
      (goto-char (point-min))
      (egr--check (concat "regexrope-success-mid" tag) 100020
                  (re-search-forward "\\(fn-1200\\) " nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-success-long" tag) 126332
                  (re-search-forward "\\(fn-1499\\) " nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-fail-whole" tag) nil
                  (re-search-forward "zzz\\(-not\\)present" nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-star" tag) nil
                  (re-search-forward "a\\{8\\}" nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-dotstar-miss" tag) nil
                  (re-search-forward ".*zzz" nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-dotstar-hit" tag) 126331
                  (re-search-forward ".*fn-1499" nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-forced-span" tag) 50001
                  (re-search-forward "\\(?:.\\|\n\\)\\{50000\\}" nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-greedy" tag) 126380
                  (re-search-forward "\\(?:.\\|\n\\)*fn-1499" nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-mb-group" tag) 27
                  (re-search-forward
                   (concat "\\(" (string #xE9 #x20AC #x4E2D) "\\)") nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-word" tag) 7
                  (re-search-forward "\\<defun\\>" nil t))
      (goto-char (point-max))
      (egr--check (concat "regexrope-backward" tag) 57560
                  (re-search-backward "fn-700 " nil t))
      (goto-char (point-min))
      (egr--check (concat "regexrope-looking" tag) t
                  (looking-at "(defun"))
      (egr--check (concat "regexrope-string" tag) 108811
                  (string-match "fn-1300 " (buffer-string)))
      (goto-char (point-min))
      (egr--check (concat "regexrope-case-fold" tag) 100020
                  (let ((case-fold-search t))
                    (re-search-forward "\\(FN-1200\\) " nil t))))))

;; looking-at through the section 442 window: match data must be exact
;; (group offsets rebased; expected values computed by hand from the
;; 1-based text "alpha(beta)gamma").
(dolist (build '(nil t))
  (with-temp-buffer
    (insert "alpha(beta)gamma")
    (when build
      (crdt--rope-char-at 0))
    (goto-char 6)
    (let ((tag (if build "-built" "-fresh")))
      (egr--check (concat "regexrope-la-match" tag) t
                  (looking-at "(\\([a-z]+\\))"))
      (egr--check (concat "regexrope-la-g0" tag) '(6 12)
                  (list (match-beginning 0) (match-end 0)))
      (egr--check (concat "regexrope-la-g1" tag) '(7 11)
                  (list (match-beginning 1) (match-end 1)))
      (goto-char 1)
      (egr--check (concat "regexrope-la-unmatched" tag) t
                  (looking-at "\\(alpha\\)\\(zzz\\)?"))
      (egr--check (concat "regexrope-la-g2" tag) nil
                  (match-beginning 2))
      (egr--check (concat "regexrope-la-g1b" tag) '(1 6)
                  (list (match-beginning 1) (match-end 1)))
      (egr--check (concat "regexrope-la-posix" tag) t
                  (progn (goto-char 6)
                         (posix-looking-at "(\\([a-z]+\\))")))
      (egr--check (concat "regexrope-la-posix-g1" tag) '(7 11)
                  (list (match-beginning 1) (match-end 1)))
      (egr--check (concat "regexrope-la-fail" tag) nil
                  (progn (goto-char 6) (looking-at "zzz"))))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
