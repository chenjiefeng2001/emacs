;;; egwalk_bfiberrss.el --- bfiber arena memory accounting -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 221.  Per-fiber bc stack arenas
;; are BC_STACK_SIZE bytes each (~4 MiB virtual on this
;; build): at the 512 cap that is ~2 GiB of VmSize but
;; only a few MiB of RSS until pages are touched, and
;; MPS root scanning does not fault them in (sections
;; 213/218: flat GC).  Measures /proc/self/status
;; VmSize/VmRSS at cold baseline, after creating 512
;; shallow fibers, after resuming each once, and after
;; freeing all + GC.  Asserts: virtual growth > 1.5 GiB while
;; RSS growth stays < 100 MiB, and virtual size returns
;; to near baseline after free.  Linux /proc only.

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defvar brs--body
  (byte-compile
   '(lambda ()
      (crdt--bfiber-yield 1)
      'done)))

(defun brs--stat-kb (key txt)
  (when (string-match (concat "^" key ":[ \t]*\\([0-9]+\\)[ \t]*kB") txt)
    (string-to-number (match-string 1 txt))))

(defun brs--stat ()
  (let ((txt (with-temp-buffer
               (insert-file-contents "/proc/self/status")
               (buffer-string))))
    (list (brs--stat-kb "VmSize" txt) (brs--stat-kb "VmRSS" txt))))

;; No warmup create/free here: freeing a first 4 MiB
;; arena raises glibc's dynamic mmap threshold, after
;; which arenas come from the heap and are retained on
;; free -- that would measure allocator policy, not
;; arena accounting.  Baseline is taken cold instead.
(garbage-collect)

(let* ((base (brs--stat))
       (idx (make-vector 512 nil)))
  (dotimes (i 512) (aset idx i (crdt--bfiber-new brs--body)))
  (let ((created (brs--stat)))
    (egr--check "bfiberrss-vsize-up" t
                (> (- (nth 0 created) (nth 0 base)) 1500000))
    (egr--check "bfiberrss-rss-small" t
                (< (- (nth 1 created) (nth 1 base)) 100000))
    (princ (format "CRDT|bfiberrss-created|vsize-delta-kb=%d|rss-delta-kb=%d|bad=%d\n"
                   (- (nth 0 created) (nth 0 base))
                   (- (nth 1 created) (nth 1 base)) egr--bad))
    (dotimes (i 512) (crdt--bfiber-resume (aref idx i)))
    (let ((resumed (brs--stat)))
      (egr--check "bfiberrss-rss-resumed" t
                  (< (- (nth 1 resumed) (nth 1 base)) 100000))
      (princ (format "CRDT|bfiberrss-resumed|rss-delta-kb=%d|bad=%d\n"
                     (- (nth 1 resumed) (nth 1 base)) egr--bad)))
    (dotimes (i 512) (crdt--bfiber-free (aref idx i)))
    (garbage-collect)
    (let ((freed (brs--stat)))
      (egr--check "bfiberrss-vsize-back" t
                  (< (abs (- (nth 0 freed) (nth 0 base))) 50000))
      (princ (format "CRDT|bfiberrss-freed|vsize-delta-kb=%d|bad=%d\n"
                     (- (nth 0 freed) (nth 0 base)) egr--bad)))))

(princ (format "CRDT|done|bad=%d\n" egr--bad))
