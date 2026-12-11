;;; blv_corrupt.el --- isolated VM swap corrupts a buffer-local default -*- lexical-binding: t; -*-
;;
;;   taskset -c 4 ./src/emacs -Q --batch -l bench/worker_vm/blv_corrupt.el
;;   BVC_CONTROL=1 taskset -c 4 ./src/emacs -Q --batch \
;;       -l bench/worker_vm/blv_corrupt.el
;;
;; The worker-VM design gives each isolated VM its own `globals' block,
;; so a `DEFVAR_LISP' variable is forwarded through a per-VM C slot
;; (`Lisp_Fwd_VM_Obj').  A buffer-local Lisp variable is represented by
;; a `struct Lisp_Buffer_Local_Value' whose `fwd' points at that slot,
;; but the cached state of the BLV -- `where', `valcell', `defcell' --
;; is process-global (one `struct Lisp_Symbol' per symbol).
;;
;; The buffer-local machinery assumes that the fwd slot always holds the
;; value of the binding named by `valcell' (section 11.5 used this for
;; `syntax-propertize--done').  Two VMs with different current buffers
;; break that invariant: when a worker is suspended inside its own temp
;; buffer, `where' names the temp buffer and `valcell' is the default
;; cell, while the *main* VM's fwd slot still holds the main buffer's
;; local value.
;;
;; The next buffer switch performed by the main thread then runs
;; `Fsymbol_value' on the old buffer's forwarded locals (buffer.c,
;; set_buffer_internal_2) and the unload half of
;; `swap_in_symval_forwarding' writes the main VM's fwd slot -- the main
;; buffer's local value -- into the *default* cell.  From then on every
;; buffer without a local binding sees that hook list; a fundamental-mode
;; process buffer with a `c-mode' hook then dies in c-before-change,
;; which is how section 32's chunked arm crashed.
;;
;; With BVC_CONTROL=1 the worker does not suspend inside its temp buffer,
;; so both the switch out and the switch back happen with `where' naming
;; the main buffer and nothing is corrupted.

(require 'cl-lib)

(defvar bvc--inside (make-channel))
(defvar bvc--resume (make-channel))

(defun bvc--worker ()
  (with-temp-buffer
    (insert "x")
    ;; Report that this VM is now suspended with `where' pointing at
    ;; the temp buffer, and wait for the main thread to act.
    (channel-send bvc--inside t)
    (unless (equal (getenv "BVC_CONTROL") "1")
      (channel-receive bvc--resume))
    (insert "y")))

(let ((a (get-buffer-create "bvc-A"))
      (c (get-buffer-create "bvc-C")))
  (with-current-buffer a
    (fundamental-mode)
    (set (make-local-variable 'before-change-functions) '(a-local)))

  (with-current-buffer a
    (make-thread #'bvc--worker "bvc-worker" nil t)
    ;; Wait until the worker is parked inside its temp buffer.
    (channel-receive bvc--inside)
    (princ (format "BVC|a-before|def=%S|val=%S\n"
                   (default-value 'before-change-functions)
                   (symbol-value 'before-change-functions)))

    ;; A buffer switch in the main thread: the load half of the swap
    ;; runs for the *old* buffer (bvc-A), so its forwarded local is
    ;; re-referenced while the shared BLV says the temp buffer is loaded.
    (with-current-buffer c
      (princ (format "BVC|c-after-switch|def=%S|val=%S\n"
                     (default-value 'before-change-functions)
                     (symbol-value 'before-change-functions)))
      (princ (format "BVC|c-insert|%S\n"
                     (condition-case err
                         (progn (insert "z") 'ok)
                       (error err)))))
    (channel-send bvc--resume t)
    ;; Let the worker finish, so the swap settles back on some buffer.
    (accept-process-output nil 0.05)
    (princ (format "BVC|final-default=%S\n"
                   (default-value 'before-change-functions)))))

(princ "BVC done\n")

;;; blv_corrupt.el ends here
