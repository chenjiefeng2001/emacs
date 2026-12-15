;;; egwalk_ropesplice.el --- splice as write-through replacement -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 299 (M1d-B).  The class-B
;; BYTE_POS_ADDR sites (editfns transpose_regions
;; in-place memmove x6, casefiddle memcpy x1) mutate
;; gap bytes through a pointer.  Under rope main
;; storage the equivalent is a branch splice:
;; buffer-snapshot-replace (rope_split/join, sections
;; 44-45).  Bench: swap adjacent ranges and single-char
;; upcase via splices; text equals the Elisp-computed
;; expectation and the gap delete+insert mirror;
;; original snapshot immutable; double swap roundtrips.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun rsp--swap (snap a b c)
  "Snapshot branch with [A,B) and [B,C) exchanged (0-based chars)."
  (let ((s1 (buffer-snapshot-substring snap a b))
        (s2 (buffer-snapshot-substring snap b c)))
    (buffer-snapshot-replace snap a c (concat s2 s1))))

(defun rsp--expected-swap (text a b c)
  (concat (substring text 0 a)
          (substring text b c)
          (substring text a b)
          (substring text c)))

(with-temp-buffer
  (insert "abcd" #xE9 "efgh" #x20AC "ijkl" #x3BB "mnop")
  (let* ((orig (buffer-string))
         (snap0 (buffer-snapshot))
         (swapped (rsp--swap snap0 2 5 9)))
    (egr--check "ropesplice-swap" (rsp--expected-swap orig 2 5 9)
                (buffer-snapshot-text swapped))
    (egr--check "ropesplice-immutable" orig
                (buffer-snapshot-text snap0))
    ;; After the swap the segments are [2,6) (was [5,9)) and
    ;; [6,9) (was [2,5)); swapping those restores the original.
    (egr--check "ropesplice-roundtrip" orig
                (buffer-snapshot-text (rsp--swap swapped 2 6 9)))
    ;; Gap mirror: same swap via delete+insert on the buffer.
    (let ((piece (concat (buffer-substring (+ 1 5) (+ 1 9))
                         (buffer-substring (+ 1 2) (+ 1 5)))))
      (delete-region (+ 1 2) (+ 1 9))
      (goto-char (+ 1 2))
      (insert piece)
      (egr--check "ropesplice-gap-mirror"
                  (buffer-snapshot-text swapped)
                  (buffer-string))))
  ;; Single-char upcases via 1-char splices (casefiddle shape).
  ;; Expected uses the same ASCII-only rule (string upcase
  ;; would also map multibyte letters such as \u00e9).
  (let ((snap (buffer-snapshot))
        (cur (buffer-string))
        (i 0)
        (n (buffer-snapshot-chars (buffer-snapshot)))
        (expected ""))
    (while (< i n)
      (let* ((ch (aref cur i))
             (newch (if (and (>= ch ?a) (<= ch ?z)) (upcase ch) ch)))
        (setq expected (concat expected (string newch)))
        (unless (= newch ch)
          (setq snap (buffer-snapshot-replace
                      snap i (1+ i) (string newch)))))
      (setq i (1+ i)))
    (egr--check "ropesplice-upcase" expected
                (buffer-snapshot-text snap)))
  ;; Delete-via-empty and insert-via-empty-range.
  (let* ((cur (buffer-string))
         (snap (buffer-snapshot))
         (deleted (buffer-snapshot-replace snap 3 6 ""))
         (inserted (buffer-snapshot-replace deleted 2 2 "ZZ")))
    (egr--check "ropesplice-delete"
                (concat (substring cur 0 3) (substring cur 6))
                (buffer-snapshot-text deleted))
    (egr--check "ropesplice-insert"
                (concat (substring cur 0 2) "ZZ"
                        (substring cur 2 3) (substring cur 6))
                (buffer-snapshot-text inserted))
    (egr--check "ropesplice-immutable2" cur
                (buffer-snapshot-text snap))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
