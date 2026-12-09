;;; bulk_transfer_undo_probe.el --- how much of the C apply is undo recording?  -*- lexical-binding: t; -*-
;;
;; Diagnostic for WORKER_VM.md section 14.  Measures the same C batch
;; apply with and without buffer undo recording, on fresh target buffers
;; so no interval already holds the properties.  Buffer creation and text
;; insertion happen outside the timed region.

;;; Code:

(require 'cl-lib)

(defconst bup--lines (string-to-number (or (getenv "BT_LINES") "20000")))
(defconst bup--rounds (string-to-number (or (getenv "BT_ROUNDS") "5")))

(defun bup--build-heavy (n)
  (dotimes (i n)
    (insert (format "(setq a%d '#s(hash-table data (k %d)))\n" i i))
    (insert (format "(setq b%d #&%d\"\\377\")\n" i (1+ (% i 8))))
    (insert (format "(setq c%d #^^[1 2 %d])\n" i i))
    (insert (format "(setq d%d (list ?\\N{LATIN SMALL LETTER A} %d))\n" i i))
    (insert (format "(setq e%d '(|x| ,@(list %d)))\n" i i))
    (insert (format "(defun g%d (x) \"multi\nline %d\" (+ x %d))\n" i i i))))

(defun bup--ms (fn)
  (when (fboundp 'igc--collect) (igc--collect))
  (let ((t0 (float-time)))
    (funcall fn)
    (* 1000.0 (- (float-time) t0))))

(defun bup--fresh (text)
  (let ((b (generate-new-buffer " *bup*")))
    (with-current-buffer b
      (emacs-lisp-mode)
      (insert text))
    b))

(defun bup--apply (buf carrier noundo)
  (with-current-buffer buf
    (if noundo
        (let ((buffer-undo-list t))
          (buffer-snapshot-apply-syntax-properties carrier))
      (buffer-snapshot-apply-syntax-properties carrier))))

(with-temp-buffer
  (emacs-lisp-mode)
  (bup--build-heavy bup--lines)
  (car (syntax-ppss (point-max)))
  (let* ((snapshot (buffer-snapshot))
         (text (buffer-substring-no-properties (point-min) (point-max)))
         (carrier (buffer-snapshot-syntax-properties snapshot)))
    (princ (format "lines %d props %d\n" bup--lines
                   (length (plist-get carrier :properties))))
    (dotimes (round bup--rounds)
      (let ((b-undo (bup--fresh text))
            (b-noundo (bup--fresh text)))
        (unwind-protect
            (let* ((undo (if (= 0 (% round 2))
                             (bup--ms (lambda () (bup--apply b-undo carrier nil)))
                           nil))
                   (noundo (bup--ms (lambda () (bup--apply b-noundo carrier t))))
                   (undo2 (or undo
                              (bup--ms (lambda () (bup--apply b-undo carrier nil))))))
              (princ (format "round %d undo_ms %.2f noundo_ms %.2f ratio %.2f\n"
                             round
                             (if (= 0 (% round 2)) undo undo2)
                             noundo
                             (/ (if (= 0 (% round 2)) undo undo2) noundo))))
          (kill-buffer b-undo)
          (kill-buffer b-noundo)))))
  (princ "done\n"))

;;; bulk_transfer_undo_probe.el ends here
