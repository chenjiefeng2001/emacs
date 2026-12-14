;;; thread-tests.el --- tests for threads. -*- lexical-binding: t -*-

;; Copyright (C) 2012-2026 Free Software Foundation, Inc.

;; This file is part of GNU Emacs.

;; GNU Emacs is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; GNU Emacs is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.

;;; Code:

(require 'thread)

;; Declare the functions in case Emacs has been configured --without-threads.
(declare-function all-threads "thread.c" ())
(declare-function condition-mutex "thread.c" (cond))
(declare-function condition-name "thread.c" (cond))
(declare-function condition-notify "thread.c" (cond &optional all))
(declare-function condition-wait "thread.c" (cond))
(declare-function current-thread "thread.c" ())
(declare-function make-condition-variable "thread.c" (mutex &optional name))
(declare-function make-mutex "thread.c" (&optional name))
(declare-function make-thread "thread.c" (function &optional name buffer-disposition))
(declare-function mutex-lock "thread.c" (mutex))
(declare-function mutex-unlock "thread.c" (mutex))
(declare-function thread--blocker "thread.c" (thread))
(declare-function thread-live-p "thread.c" (thread))
(declare-function thread-join "thread.c" (thread))
(declare-function thread-last-error "thread.c" (&optional cleanup))
(declare-function thread-name "thread.c" (thread))
(declare-function thread-signal "thread.c" (thread error-symbol data))
(declare-function thread-yield "thread.c" ())
(declare-function thread-set-buffer-disposition "thread.c" (thread value))
(declare-function thread-buffer-disposition "thread.c" (thread))
(declare-function vm-main-p "thread.c" ())
(declare-function worker-vm-switch-skips "thread.c" ())
(declare-function worker-ui-handoffs "thread.c" ())
(declare-function worker-ui-lock-waits "thread.c" ())
(declare-function worker-ui-lock-wait-us "thread.c" ())
(declare-function worker-ui-lock-blocks "thread.c" ())
(declare-function worker-ui-lock-spin-us "thread.c" ())
(declare-function worker-ui-lock-block-us "thread.c" ())
(declare-function worker-ui-lock-wait-max-us "thread.c" ())
(declare-function worker-ui-lock-block-max-us "thread.c" ())
(declare-function make-channel "thread.c" ())
(declare-function channel-send "thread.c" (channel value))
(declare-function channel-receive "thread.c" (channel))
(declare-function channel-pending-p "thread.c" (channel))
(declare-function channelp "thread.c" (object))
(defvar main-thread)

(defun threads-test--mps-p ()
  "Non-nil when this Emacs was built with the MPS collector.
Isolated-VM threads require MPS (see `make-thread'); the
worker-VM tests below skip themselves without it."
  (member "MPS" (split-string system-configuration-features)))

(ert-deftest threads-is-one ()
  "Test for existence of a thread."
  (skip-unless (featurep 'threads))
  (should (current-thread)))

(ert-deftest threads-threadp ()
  "Test of threadp."
  (skip-unless (featurep 'threads))
  (should (threadp (current-thread))))

(ert-deftest threads-type ()
  "Test of thread type."
  (skip-unless (featurep 'threads))
  (should (eq (type-of (current-thread)) 'thread)))

(ert-deftest threads-name ()
  "Test for name of a thread."
  (skip-unless (featurep 'threads))
  (should
   (string= "hi bob" (thread-name (make-thread #'ignore "hi bob")))))

(ert-deftest threads-live ()
  "Test for thread liveness."
  (skip-unless (featurep 'threads))
  (should
   (thread-live-p (make-thread #'ignore))))

(ert-deftest threads-all-threads ()
  "Simple test for `all-threads'."
  (skip-unless (featurep 'threads))
  (should (listp (all-threads))))

(ert-deftest threads-main-thread ()
  "Simple test for `all-threads'."
  (skip-unless (featurep 'threads))
  (should (eq main-thread (car (all-threads)))))

(defvar threads-test-global nil)

(defun threads-test-thread1 ()
  (setq threads-test-global 23))

(ert-deftest threads-basic ()
  "Basic thread test."
  (skip-unless (featurep 'threads))
  (should
   (progn
     (setq threads-test-global nil)
     (make-thread #'threads-test-thread1)
     (while (not threads-test-global)
       (thread-yield))
     threads-test-global)))

(ert-deftest threads-join ()
  "Test of `thread-join'."
  (skip-unless (featurep 'threads))
  (should
   (progn
     (setq threads-test-global nil)
     (let ((thread (make-thread #'threads-test-thread1)))
       (and (= (thread-join thread) 23)
            (= threads-test-global 23)
            (not (thread-live-p thread)))))))

(ert-deftest threads-join-self ()
  "Cannot `thread-join' the current thread."
  (skip-unless (featurep 'threads))
  (should-error (thread-join (current-thread))))

(defun threads-thread-sleeps ()
  "Put current thread to sleep."
  (sleep-for 5))

(ert-deftest threads-join-error ()
  "Test of error signaling from `thread-join'."
  (skip-unless (featurep 'threads))
  (let ((thread (make-thread #'threads-thread-sleeps))
        err)
    (thread-signal thread 'error '("Error signal for thread"))
    (thread-yield)
    (setq err (should-error (thread-join thread)))
    (should (equal err '(error "Error signal for thread")))))

(defvar threads-test-binding nil)

(defun threads-test-thread2 ()
  (let ((threads-test-binding 23))
    (thread-yield))
  (setq threads-test-global 23))

(ert-deftest threads-let-binding ()
  "Simple test of threads and let bindings."
  (skip-unless (featurep 'threads))
  (should
   (progn
     (setq threads-test-global nil)
     (make-thread #'threads-test-thread2)
     (while (not threads-test-global)
       (thread-yield))
     (and (not threads-test-binding)
	  threads-test-global))))

(ert-deftest threads-mutexp ()
  "Simple test of `mutexp'."
  (skip-unless (featurep 'threads))
  (should-not (mutexp 'hi)))

(ert-deftest threads-mutexp-2 ()
  "Another simple test of `mutexp'."
  (skip-unless (featurep 'threads))
  (should (mutexp (make-mutex))))

(ert-deftest threads-mutex-type ()
  "type-of mutex."
  (skip-unless (featurep 'threads))
  (should (eq (type-of (make-mutex)) 'mutex)))

(ert-deftest threads-mutex-lock-unlock ()
  "Test `mutex-lock' and unlock."
  (skip-unless (featurep 'threads))
  (should
   (let ((mx (make-mutex)))
     (mutex-lock mx)
     (mutex-unlock mx)
     t)))

(ert-deftest threads-mutex-recursive ()
  "Test mutex recursion."
  (skip-unless (featurep 'threads))
  (should
   (let ((mx (make-mutex)))
     (mutex-lock mx)
     (mutex-lock mx)
     (mutex-unlock mx)
     (mutex-unlock mx)
     t)))

(defvar threads-mutex nil)
(defvar threads-mutex-key nil)

(defun threads-test-mlock ()
  (mutex-lock threads-mutex)
  (setq threads-mutex-key 23)
  (while threads-mutex-key
    (thread-yield))
  (mutex-unlock threads-mutex))

(ert-deftest threads-mutex-contention ()
  "Test of mutex contention."
  (skip-unless (featurep 'threads))
  (should
   (progn
     (setq threads-mutex (make-mutex))
     (setq threads-mutex-key nil)
     (make-thread #'threads-test-mlock)
     ;; Wait for other thread to get the lock.
     (while (not threads-mutex-key)
       (thread-yield))
     ;; Try now.
     (setq threads-mutex-key nil)
     (mutex-lock threads-mutex)
     (mutex-unlock threads-mutex)
     t)))

(defun threads-test-mlock2 ()
  (setq threads-mutex-key 23)
  (mutex-lock threads-mutex))

(ert-deftest threads-mutex-signal ()
  "Test signaling a blocked thread."
  (skip-unless (featurep 'threads))
  (should-error
   (progn
     (setq threads-mutex (make-mutex))
     (setq threads-mutex-key nil)
     (mutex-lock threads-mutex)
     (let ((thr (make-thread #'threads-test-mlock2)))
       (while (not threads-mutex-key)
	 (thread-yield))
       (thread-signal thr 'quit nil)
       ;; `quit' is not caught by `should-error'.  We must indicate it.
       (condition-case nil
           (thread-join thr)
         (quit (signal 'error nil)))))))

(defun threads-test-io-switch ()
  (setq threads-test-global 23))

(ert-deftest threads-io-switch ()
  "Test that `accept-process-output' causes thread switch."
  (skip-unless (featurep 'threads))
  (should
   (progn
     (setq threads-test-global nil)
     (make-thread #'threads-test-io-switch)
     (while (not threads-test-global)
       (accept-process-output nil 1))
     threads-test-global)))

(ert-deftest threads-condvarp ()
  "Simple test of `condition-variable-p'."
  (skip-unless (featurep 'threads))
  (should-not (condition-variable-p 'hi)))

(ert-deftest threads-condvarp-2 ()
  "Another simple test of `condition-variable-p'."
  (skip-unless (featurep 'threads))
  (should (condition-variable-p (make-condition-variable (make-mutex)))))

(ert-deftest threads-condvar-type ()
  "type-of condvar"
  (skip-unless (featurep 'threads))
  (should (eq (type-of (make-condition-variable (make-mutex)))
	      'condition-variable)))

(ert-deftest threads-condvar-mutex ()
  "Simple test of `condition-mutex'."
  (skip-unless (featurep 'threads))
  (should
   (let ((m (make-mutex)))
     (eq m (condition-mutex (make-condition-variable m))))))

(ert-deftest threads-condvar-name ()
  "Simple test of `condition-name'."
  (skip-unless (featurep 'threads))
  (should
     (eq nil (condition-name (make-condition-variable (make-mutex))))))

(ert-deftest threads-condvar-name-2 ()
  "Another simple test of `condition-name'."
  (skip-unless (featurep 'threads))
  (should
     (string= "hi bob"
	      (condition-name (make-condition-variable (make-mutex)
						       "hi bob")))))

(defun threads-call-error ()
  "Call `error'."
  (error "Error is called"))

;; This signals an error internally; the error should be caught.
(defun threads-custom ()
  (defcustom threads-custom-face 'highlight
    "Face used for thread customizations."
    :type 'face
    :group 'widget-faces))

(ert-deftest threads-errors ()
  "Test what happens when a thread signals an error."
  (skip-unless (featurep 'threads))
  (let (th1 th2)
    (setq th1 (make-thread #'threads-call-error "call-error"))
    (should (threadp th1))
    (while (thread-live-p th1)
      (thread-yield))
    (should (equal (thread-last-error)
                   '(error "Error is called")))
    (should (equal (thread-last-error 'cleanup)
                   '(error "Error is called")))
    (should-not (thread-last-error))
    (setq th2 (make-thread #'threads-custom "threads-custom"))
    (should (threadp th2))))

(ert-deftest threads-sticky-point ()
  "Test bug #25165 with point movement in cloned buffer."
  (skip-unless (featurep 'threads))
  (with-temp-buffer
    (insert "Lorem ipsum dolor sit amet, consectetur adipiscing elit.")
    (goto-char (point-min))
    (clone-indirect-buffer nil nil)
    (forward-char 20)
    (sit-for 1)
    (should (= (point) 21))))

(ert-deftest threads-signal-early ()
  "Test signaling a thread as soon as it is started by the OS."
  (skip-unless (featurep 'threads))
  (let ((thread
         (make-thread (lambda ()
                        (while t (thread-yield))))))
    (thread-signal thread 'error nil)
    (sit-for 1)
    (should-not (thread-live-p thread))
    (should (equal (thread-last-error) '(error)))))

(ert-deftest threads-signal-main-thread ()
  "Test signaling the main thread."
  (skip-unless (featurep 'threads))
  ;; We cannot use `ert-with-message-capture', because threads do not
  ;; know let-bound variables.
  (with-current-buffer "*Messages*"
    (let (buffer-read-only)
      (erase-buffer))
    (let ((thread
           (make-thread (lambda () (thread-signal main-thread 'error nil)))))
      (while (thread-live-p thread)
        (thread-yield))
      (read-event nil nil 0.1)
      ;; No error has been raised, which is part of the test.
      (should
       (string-match
        (format-message "Error %s: (error nil)" thread)
        (buffer-string ))))))

(defvar threads-condvar nil)

(defun threads-test-condvar-wait ()
  ;; Wait for condvar to be notified.
  (with-mutex (condition-mutex threads-condvar)
    (condition-wait threads-condvar))
  ;; Wait again, it will be signaled.
  (with-mutex (condition-mutex threads-condvar)
    (condition-wait threads-condvar)))

(ert-deftest threads-condvar-wait ()
  "Test waiting on conditional variable."
  (skip-unless (featurep 'threads))
  (let ((cv-mutex (make-mutex))
        new-thread)
    ;; We could have spurious threads from the previous tests still
    ;; running; wait for them to die.
    (while (> (length (all-threads)) 1)
      (thread-yield))
    (setq threads-condvar (make-condition-variable cv-mutex))
    (setq new-thread (make-thread #'threads-test-condvar-wait))

    ;; Make sure new-thread is alive.
    (should (thread-live-p new-thread))
    (should (= (length (all-threads)) 2))
    ;; Wait for new-thread to become blocked on the condvar.
    (while (not (eq (thread--blocker new-thread) threads-condvar))
      (thread-yield))

    ;; Notify the waiting thread.
    (with-mutex cv-mutex
      (condition-notify threads-condvar t))
    ;; Allow new-thread to process the notification.
    (sleep-for 0.1)
    ;; Make sure the thread is still there.  This used to fail due to
    ;; a bug in thread.c:condition_wait_callback.
    (should (thread-live-p new-thread))
    (should (= (length (all-threads)) 2))
    (should (eq (thread--blocker new-thread) threads-condvar))

    ;; Signal the thread.
    (thread-signal new-thread 'error '("Die, die, die!"))
    (sleep-for 0.1)
    ;; Make sure the thread died.
    (should (= (length (all-threads)) 1))
    (should (equal (thread-last-error) '(error "Die, die, die!")))))

(ert-deftest threads-test-bug33073 ()
  (skip-unless (fboundp 'make-thread))
  (let ((th (make-thread 'ignore)))
    (should-not (equal th main-thread))))

(ert-deftest thread-buffer-disposition-t ()
  "Test not being able to kill a bg thread's buffer."
  (skip-unless (featurep 'threads))
  (let ((buf (get-buffer-create " *thread-buffer-killable-nil*"))
        thread)
    (with-current-buffer buf
      (setq thread
            (make-thread
             (lambda ()
               (sleep-for 0.1))
             nil
             t)))
    (kill-buffer buf)
    (should (buffer-live-p buf))
    ;; No error:
    (thread-join thread)))

(ert-deftest thread-buffer-disposition-nil ()
  "Test killing a bg thread's buffer."
  (skip-unless (featurep 'threads))
  (let ((buf (get-buffer-create " *thread-buffer-killable-t*"))
        thread)
    (with-current-buffer buf
      (setq thread
            (make-thread
             (lambda ()
               (sleep-for 0.1)))))
    (kill-buffer buf)
    (should-not (buffer-live-p buf))
    (should-error
     (thread-join thread)
     :type 'thread-buffer-killed)))

(ert-deftest thread-buffer-disposition-silently ()
  "Test killing a bg thread's buffer silently."
  (skip-unless (featurep 'threads))
  (let ((buf (get-buffer-create " *thread-buffer-killable-t*"))
        thread)
    (with-current-buffer buf
      (setq thread
            (make-thread
             (lambda ()
               (sleep-for 0.1))
             nil
             'silently)))
    (kill-buffer buf)
    (should-not (buffer-live-p buf))
    (thread-join thread)))

(ert-deftest thread-set-buffer-disposition ()
  "Test being able to modify a thread's buffer disposition."
  (skip-unless (featurep 'threads))
  (let ((thread (make-thread #'ignore)))
    (should (eq (thread-buffer-disposition thread) nil))
    (thread-set-buffer-disposition thread t)
    (should (eq (thread-buffer-disposition thread) t))))

(ert-deftest thread-set-buffer-disposition-main-thread ()
  "Test not being able to modify main thread's buffer disposition."
  (skip-unless (featurep 'threads))
  (should (null (thread-buffer-disposition main-thread)))
  (should-error (thread-set-buffer-disposition main-thread t)
                :type 'wrong-type-argument))

(defvar threads-test--var 'global)

(ert-deftest threads-test-bug48990 ()
  (skip-unless (fboundp 'make-thread))
  (let ((buf1 (generate-new-buffer " thread-test"))
        (buf2 (generate-new-buffer " thread-test")))
    (with-current-buffer buf1
      (setq-local threads-test--var 'local1))
    (with-current-buffer buf2
      (setq-local threads-test--var 'local2))
    (let ((seen nil))
      (with-current-buffer buf1
        (should (eq threads-test--var 'local1))
        (make-thread (lambda () (setq seen threads-test--var))))
      (with-current-buffer buf2
        (should (eq threads-test--var 'local2))
        (let ((threads-test--var 'let2))
          (should (eq threads-test--var 'let2))
          (while (not seen)
            (thread-yield))
          (should (eq threads-test--var 'let2))
          (should (eq seen 'local1)))
        (should (eq threads-test--var 'local2)))
      (should (eq threads-test--var 'global)))))

;; Worker-VM demo (WORKER_VM.md): an isolated thread has private global
;; slots for C-defined variables, while an ordinary thread shares them.
;; print-length is a DEFVAR_LISP global, so it goes through the
;; Lisp_Fwd_VM_Obj indirection.
(ert-deftest threads-test-isolated-vm-globals ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (threads-test--mps-p))
  ;; NOT let-bound: a let binding on a forwarded variable is re-applied
  ;; by the thread switch on resume and would mask the worker's write.
  (let ((saved print-length)
        (saved-int undo-limit)
        (saved-bool print-quoted))
    (unwind-protect
        (progn
          ;; ordinary thread shares
          (setq print-length nil)
          (thread-join (make-thread (lambda () (setq print-length 7))))
          (should (equal print-length 7))
          ;; isolated thread has its own copy
          (setq print-length nil)
          (let ((inside
                 (thread-join
                  (make-thread (lambda ()
                                 (setq print-length 5)
                                 (garbage-collect)
                                 print-length)
                               nil nil t))))
            (should (equal inside 5))
            (should (equal print-length nil)))
          ;; several isolated threads, each private
          (let ((ts (mapcar (lambda (i)
                              (make-thread (lambda ()
                                             (setq print-length i)
                                             (garbage-collect)
                                             print-length)
                                           nil nil t))
                            '(10 11 12 13))))
            (should (equal (mapcar #'thread-join ts) '(10 11 12 13)))
            (should (equal print-length nil)))
          ;; Int and Bool globals take the same route
          (setq undo-limit 111 print-quoted nil)
          (thread-join
           (make-thread (lambda ()
                          (setq undo-limit 222 print-quoted t)
                          (garbage-collect))
                        nil nil t))
          (should (equal undo-limit 111))
          (should (equal print-quoted nil)))
      (setq print-length saved
            undo-limit saved-int
            print-quoted saved-bool))))

;; Worker-VM stage 5 (WORKER_VM.md section 43): buffer-local values
;; have a per-VM loaded-binding cache.  An isolated worker parked
;; inside its own temp buffer must not let a main-thread buffer
;; switch unload the main VM's forwarding slot into the worker's
;; binding cell (which used to corrupt the default value).
(ert-deftest threads-test-isolated-vm-buffer-local-cache ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'make-channel))
  (skip-unless (threads-test--mps-p))
  (let ((inside (make-channel))
        (resume (make-channel))
        (a (get-buffer-create "threads-blv-A"))
        (c (get-buffer-create "threads-blv-C"))
        (saved-default (default-value 'before-change-functions)))
    (unwind-protect
        (progn
          (with-current-buffer a
            (fundamental-mode)
            (set (make-local-variable 'before-change-functions)
                 '(blv-local-marker)))
          (let ((th (make-thread
                     (lambda ()
                       (with-temp-buffer
                         (insert "x")
                         (channel-send inside t)
                         (channel-receive resume)
                         (insert "y")))
                     "threads-blv" nil t)))
            (channel-receive inside)
            (should (equal (default-value 'before-change-functions)
                           saved-default))
            (with-current-buffer c
              (should (equal (default-value 'before-change-functions)
                             saved-default))
              (insert "z"))
            (channel-send resume t)
            (thread-join th)
            (should (equal (default-value 'before-change-functions)
                           saved-default))))
      (set-default 'before-change-functions saved-default)
      (when (buffer-live-p a) (kill-buffer a))
      (when (buffer-live-p c) (kill-buffer c)))))

;; Channel primitive (worker-VM stage 4).

(ert-deftest threads-test-channel ()
  (skip-unless (fboundp 'make-channel))
  (let ((ch (make-channel)))
    (should (channelp ch))
    (should-not (channel-pending-p ch))
    (should (equal (channel-send ch 'a) 'a))
    (channel-send ch 'b)
    (should (channel-pending-p ch))
    (should (eq (channel-receive ch) 'a))
    (should (eq (channel-receive ch) 'b))
    (should-not (channel-pending-p ch))))

(ert-deftest threads-test-channel-cross-thread ()
  (skip-unless (fboundp 'make-channel))
  (let ((ch (make-channel)))
    ;; worker sends, main receives after join
    (thread-join (make-thread (lambda () (channel-send ch 42))))
    (should (= (channel-receive ch) 42))
    ;; main sends, worker receives
    (channel-send ch 7)
    (should (= (thread-join (make-thread (lambda () (channel-receive ch)))) 7))
    ;; blocking receive: the worker sends after the main thread waits
    (let ((th (make-thread (lambda () (sleep-for 0.2) (channel-send ch 'late)))))
      (should (eq (channel-receive ch) 'late))
      (thread-join th))
    ;; GC with queued messages keeps them alive
    (channel-send ch (list 1 2 3))
    (channel-send ch 'x)
    (garbage-collect)
    (should (equal (channel-receive ch) '(1 2 3)))
    (should (eq (channel-receive ch) 'x))))

;; A worker's `channel-send' must wake the main thread out of `select'
;; instead of waiting for the `accept-process-output' timeout.  The 1 s
;; timeout makes the check discriminating: without the wakeup pipe the
;; single accept below blocks for the full second and the 0.4 s elapsed
;; gate fails.  A timer also has to run during that wait, proving that
;; the main thread stays in its event loop rather than blocking in
;; `channel-receive'.
(ert-deftest threads-test-channel-wakes-select ()
  (skip-unless (fboundp 'make-channel))
  (skip-unless (fboundp 'make-thread))
  (skip-unless (threads-test--mps-p))
  (let* ((ch (make-channel))
         (timer-fired nil)
         (start (float-time))
         (th (make-thread (lambda () (sleep-for 0.05) (channel-send ch 'woke))
                          "channel-waker" nil t)))
    (run-at-time 0.01 nil (lambda () (setq timer-fired t)))
    (while (and (not (channel-pending-p ch))
                (< (- (float-time) start) 2.0))
      (accept-process-output nil 1.0))
    (should timer-fired)
    (should (channel-pending-p ch))
    (should (< (- (float-time) start) 0.4))
    (should (eq (channel-receive ch) 'woke))
    (thread-join th)))

;; Worker-VM stage 3 consumer: a snapshot crosses into an isolated VM and
;; is parsed there.  The worker must read the immutable rope, not the main
;; buffer's live gap text, so the parse stays valid after a main edit.
(ert-deftest threads-test-snapshot-parse-in-isolated-vm ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot-text))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(a (b) \"str\" ; comment\n (c))\n")
    (goto-char (point-max))
    (let* ((snap (buffer-snapshot))
           (ppss (syntax-ppss (point-max)))
           (expected (list (nth 0 ppss) (nth 3 ppss)
                           (nth 4 ppss) (nth 9 ppss)))
           (ch (make-channel))
           (worker
            (make-thread
             (lambda ()
               (let ((snap (channel-receive ch)))
                 (with-temp-buffer
                   (emacs-lisp-mode)
                   (insert (buffer-snapshot-text snap))
                   (garbage-collect)
                   (let ((p (syntax-ppss (point-max))))
                     (list (nth 0 p) (nth 3 p) (nth 4 p) (nth 9 p))))))
             nil nil t)))
      (channel-send ch snap)
      ;; Main's text changes while the worker parses the old revision.
      (goto-char (point-min))
      (insert "(")
      (garbage-collect)
      (should-not (buffer-snapshot-valid-p snap))
      (should (equal (buffer-snapshot-text snap)
                     "(a (b) \"str\" ; comment\n (c))\n"))
      (should (equal (thread-join worker) expected)))))

;; Worker-VM service prototype: one isolated VM answers `syntax-ppss'
;; queries about a snapshot (WORKER_VM.md sections 11 and 22).  This
;; lives in the test file on purpose: it is a verifiable prototype, not
;; a stable public API.  The worker keeps the last snapshot's text in a
;; buffer, keyed by the source buffer and modiff, so repeated queries
;; reuse both the inserted text and the `syntax-ppss' cache.  When the
;; source changed, it refreshes the cache with `buffer-snapshot-diff',
;; so typing one character copies that character instead of the whole
;; buffer; only a different source buffer rebuilds from scratch.  The
;; reply carries the action (`rebuild', `patch' or `reuse') so the
;; caller and the tests can see which path ran.  A result is only
;; published while `buffer-snapshot-valid-p' still holds and the reply
;; still carries the snapshot's modiff; otherwise the caller retakes
;; the snapshot and retries.  Each service instance has an epoch, so a
;; reply from a restarted service is discarded rather than committed.
;; A queued `(cancel id)' suppresses the matching query's reply, and a
;; quit or wait timeout cancels the in-flight id.

(defvar worker-vm-service--conn nil)
(defvar worker-vm-service--next-id 0)
(defvar worker-vm-service--retries 0)
(defvar worker-vm-service--rebuilds 0)
(defvar worker-vm-service--patches 0)
(defvar worker-vm-service--epoch 0)
(defvar worker-vm-service--cancelled 0)
(defvar worker-vm-service--epoch-misses 0)
(defvar worker-vm-service-after-reply-hook nil)

(defun worker-vm-service--cache-size-ok-p (snap)
  "Non-nil when the worker cache has SNAP's character count.
A cheap post-rebuild/post-patch consistency check: the patch offsets
are character offsets, so a length mismatch means the hunk arithmetic
went wrong."
  (= (buffer-size) (buffer-snapshot-chars snap)))

(defun worker-vm-service--apply-hunks (hunks)
  "Apply HUNKS, whose offsets are into the cached text, to the current buffer.
The hunks come from `buffer-snapshot-diff-hunks' and are applied in
order; each later hunk's offsets are shifted by the net length change
of the earlier ones."
  (let ((delta 0))
    (dolist (hunk hunks)
      (let* ((beg (aref hunk 0))
             (end (aref hunk 1))
             (repl (aref hunk 2))
             (from (+ 1 beg delta))
             (to (+ 1 end delta)))
        (delete-region from to)
        (goto-char from)
        (insert repl)
        (setq delta (+ delta (- (length repl) (- end beg))))))))

(defun worker-vm-service--worker (req out)
  (let ((cache-source nil)
        (cache-modiff nil)
        (cache-snapshot nil)
        (cache-buffer nil)
        (cancelled nil))
    (catch 'worker-vm-service-stop
      (condition-case err
          (while t
            (let ((msg (channel-receive req)))
              (cond
               ((eq (car msg) 'stop)
                (when (buffer-live-p cache-buffer)
                  (kill-buffer cache-buffer))
                (channel-send out (list 'stopped))
                (throw 'worker-vm-service-stop nil))
               ((eq (car msg) 'cancel)
                ;; A request cancelled before the worker reached it.
                ;; It may still be followed by its query message, which
                ;; is then answered with no syntax result.
                (push (nth 1 msg) cancelled))
               (t
                (let* ((id (nth 1 msg))
                       (snap (nth 2 msg))
                       (pos (nth 3 msg))
                       (source (buffer-snapshot-buffer snap))
                       (modiff (buffer-snapshot-modiff snap))
                       (action nil))
                  ;; Drop cancels for ids already handled, so the list
                  ;; stays bounded under a long-lived worker.
                  (let (keep)
                    (dolist (x cancelled)
                      (when (>= x id) (push x keep)))
                    (setq cancelled keep))
                  (if (memql id cancelled)
                      (progn
                        (setq cancelled (delq id cancelled))
                        ;; Acknowledge the cancellation so a test (or a
                        ;; protocol tracer) can see it was not a lost
                        ;; message.  No syntax result is sent.
                        (channel-send out (list 'canceled id)))
                    (progn
                      (cond
                       ((or (null cache-buffer)
                            (not (eq cache-source source)))
                        (setq action 'rebuild)
                        (when (buffer-live-p cache-buffer)
                          (kill-buffer cache-buffer))
                        (setq cache-buffer
                              (generate-new-buffer " *worker-vm snapshot*")
                              cache-source source
                              cache-modiff modiff
                              cache-snapshot snap)
                        (with-current-buffer cache-buffer
                          (emacs-lisp-mode)
                          (insert (buffer-snapshot-text snap))
                          (set-buffer-modified-p nil)
                          (unless (worker-vm-service--cache-size-ok-p snap)
                            (error "Rebuild size mismatch"))))
                       ((eql cache-modiff modiff)
                        ;; Same text tick; a property-only change lands here.
                        (setq action 'reuse))
                       (t
                        ;; The source text changed: patch the cache with the
                        ;; bounded multi-hunk rope diff instead of
                        ;; reinserting the whole text.
                        (let ((hunks (buffer-snapshot-diff-hunks
                                      cache-snapshot snap 16)))
                          (if (null hunks)
                              (setq action 'reuse)
                            (setq action 'patch)
                            (with-current-buffer cache-buffer
                              (worker-vm-service--apply-hunks hunks)
                              (set-buffer-modified-p nil)
                              (unless (worker-vm-service--cache-size-ok-p snap)
                                (error "Patch size mismatch"))))))
                        (setq cache-modiff modiff
                              cache-snapshot snap)))
                      (with-current-buffer cache-buffer
                        (setq pos (min (max 1 pos) (point-max)))
                        (let ((p (syntax-ppss pos)))
                          (channel-send out
                                        (list 'reply id
                                              (nth 0 p) (nth 3 p)
                                              (nth 4 p) (nth 9 p)
                                              action modiff))))))))))
        (error (channel-send out (list 'error err)))))))

(defun worker-vm-service-start (&optional buffer)
  (when worker-vm-service--conn
    (worker-vm-service-stop))
  (let* ((req (make-channel))
         (out (make-channel))
         (buf (or buffer (current-buffer)))
         (thread (make-thread
                  (lambda () (worker-vm-service--worker req out))
                  "worker-vm-service" 'silently t)))
    (setq worker-vm-service--epoch (1+ worker-vm-service--epoch)
          worker-vm-service--conn
          (list :req req :out out :thread thread :buffer buf
                :epoch worker-vm-service--epoch)
          worker-vm-service--next-id 0
          worker-vm-service--retries 0
          worker-vm-service--rebuilds 0
          worker-vm-service--patches 0
          worker-vm-service--cancelled 0
          worker-vm-service--epoch-misses 0
          worker-vm-service-after-reply-hook nil)
    worker-vm-service--conn))

(defun worker-vm-service-stop ()
  (let ((conn worker-vm-service--conn))
    (when conn
      (channel-send (plist-get conn :req) '(stop))
      (thread-join (plist-get conn :thread))
      (setq worker-vm-service--epoch (1+ worker-vm-service--epoch)
            worker-vm-service--conn nil))))

;; Wait for a reply without blocking the event loop.  A blocking
;; `channel-receive' would freeze timers and input for the whole
;; computation.  Instead, sleep in `accept-process-output', which the
;; worker's `channel-send' wakes through the wakeup pipe
;; (thread.c/process.c; see WORKER_VM.md section 11.1), then drain the
;; now-nonempty channel.  The call still returns only when the reply
;; arrives: this is cooperative waiting, not a callback API.
(defun worker-vm-service--wait-for-reply (out)
  (let ((deadline (+ (float-time) 5.0)))
    (while (and (not (channel-pending-p out))
                (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (when (and (not (channel-pending-p out))
               (>= (float-time) deadline))
      (error "Timed out waiting for worker reply"))))

(defun worker-vm-service--receive (id)
  (let ((out (plist-get worker-vm-service--conn :out)))
    (catch 'worker-vm-service-reply
      (while t
        (worker-vm-service--wait-for-reply out)
        (let ((msg (channel-receive out)))
          (cond
           ((null msg)
            (error "Worker service stopped or was signaled"))
           ((and (eq (car msg) 'reply) (eql (nth 1 msg) id))
            (throw 'worker-vm-service-reply msg))
           ((eq (car msg) 'error)
            (throw 'worker-vm-service-reply msg))
           ((eq (car msg) 'stopped)
            (throw 'worker-vm-service-reply msg))
           ((eq (car msg) 'canceled)
            ;; A cancellation acknowledgement for some id; continue
            ;; waiting for the reply to our own request.
            nil)))))))

(defun worker-vm-service-query (pos &optional max-attempts)
  (let ((conn worker-vm-service--conn)
        (attempts 0)
        (limit (or max-attempts 5))
        result)
    (unless conn (error "No worker service is running"))
    (while (and (not result) (< attempts limit))
      (setq attempts (1+ attempts))
      ;; A restart gives the service a new epoch.  Discard anything
      ;; produced under the old one rather than committing it.
      (unless (and conn
                   (eq conn worker-vm-service--conn)
                   (eql (plist-get conn :epoch) worker-vm-service--epoch))
        (setq conn worker-vm-service--conn)
        (when conn
          (setq worker-vm-service--epoch-misses
                (1+ worker-vm-service--epoch-misses))))
      (unless conn (error "Worker service was stopped"))
      (unless (thread-live-p (plist-get conn :thread))
        (error "Worker service thread is not running: %S" (thread-last-error)))
      (unless (buffer-live-p (plist-get conn :buffer))
        (error "Worker service source buffer was killed"))
      (let* ((source (plist-get conn :buffer))
             (epoch (plist-get conn :epoch))
             (snap (buffer-snapshot source))
             (modiff (buffer-snapshot-modiff snap))
             (id (setq worker-vm-service--next-id
                       (1+ worker-vm-service--next-id)))
             (reply (condition-case err
                        (progn
                          (channel-send (plist-get conn :req)
                                        (list 'query id snap pos))
                          (worker-vm-service--receive id))
                      (quit
                       (channel-send (plist-get conn :req) (list 'cancel id))
                       (setq worker-vm-service--cancelled
                             (1+ worker-vm-service--cancelled))
                       (signal (car err) (cdr err)))
                      (error
                       (channel-send (plist-get conn :req) (list 'cancel id))
                       (setq worker-vm-service--cancelled
                             (1+ worker-vm-service--cancelled))
                       (signal (car err) (cdr err))))))
        (when (eq (car reply) 'error)
          (error "Worker error: %S" (nth 1 reply)))
        (when worker-vm-service-after-reply-hook
          (funcall worker-vm-service-after-reply-hook snap))
        (if (or (not (eq conn worker-vm-service--conn))
                (not (eql epoch worker-vm-service--epoch)))
            (setq worker-vm-service--epoch-misses
                  (1+ worker-vm-service--epoch-misses)
                  conn worker-vm-service--conn)
          (pcase (nth 6 reply)
            ('rebuild (setq worker-vm-service--rebuilds
                            (1+ worker-vm-service--rebuilds)))
            ('patch (setq worker-vm-service--patches
                          (1+ worker-vm-service--patches))))
          (if (and (eql (nth 7 reply) modiff)
                   (buffer-snapshot-valid-p snap))
              (setq result (list (nth 2 reply) (nth 3 reply)
                                 (nth 4 reply) (nth 5 reply)))
            (setq worker-vm-service--retries
                  (1+ worker-vm-service--retries)))))
      (when (and (not result) (>= attempts limit))
        (error "Snapshot stayed stale after %d attempts" attempts)))
    result))

(ert-deftest threads-worker-vm-service-query ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(a (b) \"str\" ; comment\n (c))\n")
    (worker-vm-service-start (current-buffer))
    (unwind-protect
        (let* ((want (syntax-ppss (point-max)))
               (first (worker-vm-service-query (point-max)))
               (second (worker-vm-service-query (point-max))))
          (should (equal first
                         (list (nth 0 want) (nth 3 want)
                               (nth 4 want) (nth 9 want))))
          (should (equal second first))
          ;; Two queries, one snapshot text: the worker reused its buffer.
          (should (= worker-vm-service--rebuilds 1))
          (should (= worker-vm-service--patches 0))
          (should (= worker-vm-service--retries 0)))
      (worker-vm-service-stop))))

(ert-deftest threads-worker-vm-service-stale-retry ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(a (b) \"str\" ; comment\n (c))\n")
    (goto-char (point-max))
    (let ((edited nil))
      (worker-vm-service-start (current-buffer))
      (unwind-protect
          (progn
            (setq worker-vm-service-after-reply-hook
                  (lambda (_snap)
                    (unless edited
                      (setq edited t)
                      (save-excursion
                        (goto-char (point-min))
                        (insert "(")))))
            (let* ((got (worker-vm-service-query (point-max)))
                   (want (syntax-ppss (point-max))))
              (should edited)
              ;; The first reply was discarded; one retry committed a
              ;; result computed from a fresh snapshot, and the cache was
              ;; refreshed with the one-character rope diff.
              (should (= worker-vm-service--retries 1))
              (should (= worker-vm-service--rebuilds 1))
              (should (= worker-vm-service--patches 1))
              (should (equal got
                             (list (nth 0 want) (nth 3 want)
                                   (nth 4 want) (nth 9 want))))))
        (setq worker-vm-service-after-reply-hook nil)
        (worker-vm-service-stop)))))

(ert-deftest threads-worker-vm-service-incremental ()
  "An edit between queries is applied to the worker cache as a rope diff."
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot-diff))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(a (b) \"str\" ; comment\n (c))\n")
    (worker-vm-service-start (current-buffer))
    (unwind-protect
        (progn
          (worker-vm-service-query (point-max))
          (should (= worker-vm-service--rebuilds 1))
          (should (= worker-vm-service--patches 0))
          ;; Change the text, then ask about the new revision.  The
          ;; worker patches its cached buffer instead of reinserting.
          (goto-char (point-min))
          (insert "(")
          (let ((got (worker-vm-service-query (point-max)))
                (want (syntax-ppss (point-max))))
            (should (= worker-vm-service--rebuilds 1))
            (should (= worker-vm-service--patches 1))
            (should (= worker-vm-service--retries 0))
            (should (equal got
                           (list (nth 0 want) (nth 3 want)
                                 (nth 4 want) (nth 9 want))))))
      (worker-vm-service-stop))))

(ert-deftest threads-worker-vm-service-multi-hunk ()
  "One query after three distant edits applies a bounded hunk patch."
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot-diff))
  (skip-unless (fboundp 'buffer-snapshot-diff-hunks))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (dotimes (_ (* 8 1024))
      (insert "(a) "))
    (worker-vm-service-start (current-buffer))
    (unwind-protect
        (progn
          (worker-vm-service-query (point-max))
          (should (= worker-vm-service--rebuilds 1))
          (should (= worker-vm-service--patches 0))
          (let* ((s0 (buffer-snapshot))
                 (delta 0))
            (dolist (spot (list 4096 (* 4 4096) (* 7 4096)))
              (goto-char (1+ (+ spot delta)))
              (insert "(")
              (setq delta (1+ delta)))
            (let ((s1 (buffer-snapshot)))
              ;; Three separated hunks locally; the worker patch path
              ;; must apply all of them to keep the cache in sync.
              (should (= (length (buffer-snapshot-diff-hunks s0 s1 16)) 3)))
            (let ((got (worker-vm-service-query (point-max)))
                  (want (syntax-ppss (point-max))))
              (should (= worker-vm-service--rebuilds 1))
              (should (= worker-vm-service--patches 1))
              (should (= worker-vm-service--retries 0))
              (should (equal got
                             (list (nth 0 want) (nth 3 want)
                                   (nth 4 want) (nth 9 want)))))))
      (worker-vm-service-stop))))

(ert-deftest threads-worker-vm-service-killed-source ()
  "A query whose source buffer was killed signals a clear error."
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(a (b))\n")
    (worker-vm-service-start (current-buffer))
    (unwind-protect
        (progn
          (kill-buffer (current-buffer))
          (let ((err (should-error (worker-vm-service-query 1)
                                   :type 'error)))
            (should (string-match-p "killed" (cadr err)))))
      (worker-vm-service-stop))))

(ert-deftest threads-worker-vm-service-cancel ()
  "A cancel queued before its query suppresses the syntax reply."
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(a (b))\n")
    (worker-vm-service-start (current-buffer))
    (unwind-protect
        (let* ((conn worker-vm-service--conn)
               (req (plist-get conn :req))
               (out (plist-get conn :out))
               (snap (buffer-snapshot))
               (id 10000))
          (channel-send req (list 'cancel id))
          (channel-send req (list 'query id snap (point-max)))
          (worker-vm-service--wait-for-reply out)
          ;; The worker acknowledges the cancel and sends no syntax.
          (should (equal (channel-receive out) (list 'canceled id)))
          ;; The same worker still serves the next request.
          (let ((got (worker-vm-service-query (point-max)))
                (want (syntax-ppss (point-max))))
            (should (= worker-vm-service--rebuilds 1))
            (should (equal got
                           (list (nth 0 want) (nth 3 want)
                                 (nth 4 want) (nth 9 want)))))
      (worker-vm-service-stop)))))

(ert-deftest threads-worker-vm-service-epoch-restart ()
  "A reply from a previous service epoch is discarded, not committed."
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'buffer-snapshot))
  (skip-unless (threads-test--mps-p))
  (require 'syntax)
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(a (b) \"str\")\n")
    (worker-vm-service-start (current-buffer))
    (let ((restarted nil))
      (unwind-protect
          (progn
            (setq worker-vm-service-after-reply-hook
                  (lambda (_snap)
                    (unless restarted
                      (setq restarted t)
                      (worker-vm-service-stop)
                      (worker-vm-service-start (current-buffer)))))
            (let ((got (worker-vm-service-query (point-max)))
                  (want (syntax-ppss (point-max))))
              (should restarted)
              ;; The first reply belonged to the old epoch; a new worker
              ;; rebuilt and answered the retry.
              (should (= worker-vm-service--epoch-misses 1))
              (should (= worker-vm-service--rebuilds 1))
              (should (equal got
                             (list (nth 0 want) (nth 3 want)
                                   (nth 4 want) (nth 9 want))))))
        (setq worker-vm-service-after-reply-hook nil)
        (worker-vm-service-stop)))))

(defvar threads-test--plain 1)

(ert-deftest threads-test-isolated-vm-plain-symbol ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (threads-test--mps-p))
  (let ((saved threads-test--plain))
    (unwind-protect
        (progn
          (setq threads-test--plain 1)
          ;; an isolated setq stays private
          (should (equal
                   (thread-join
                    (make-thread (lambda ()
                                   (setq threads-test--plain 2)
                                   (garbage-collect)
                                   threads-test--plain)
                                 nil nil t))
                   2))
          (should (equal threads-test--plain 1))
          ;; an isolated let is private too
          (should (equal
                   (thread-join
                    (make-thread (lambda ()
                                   (let ((threads-test--plain 10))
                                     (garbage-collect)
                                     threads-test--plain))
                                 nil nil t))
                   10))
          (should (equal threads-test--plain 1)))
      (setq threads-test--plain saved))))

;; Stage 5: an isolated VM's dynamic binding survives a real thread
;; switch without the unbind/rebind swap, while the main VM keeps its
;; own value in the shared symbol cell.  The debug counter proves the
;; skip path actually ran.
(ert-deftest threads-test-isolated-vm-let-across-switch ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'worker-vm-switch-skips))
  (skip-unless (threads-test--mps-p))
  (let ((saved threads-test--plain)
        (before (worker-vm-switch-skips))
        ;; Two one-way channels: a single channel would race, because a
        ;; worker that runs before the main thread receives could
        ;; consume its own "ready" message (the queue is FIFO and
        ;; shared).
        (ready (make-channel))
        (go (make-channel)))
    (unwind-protect
        (progn
          (setq threads-test--plain 1)
          (let ((worker
                 (make-thread
                  (lambda ()
                    (let ((threads-test--plain 10))
                      (channel-send ready 'ready)
                      ;; Blocking receive releases the global lock: a
                      ;; genuine switch happens while the let is live.
                      (channel-receive go)
                      (garbage-collect)
                      threads-test--plain))
                  nil nil t)))
            (should (eq (channel-receive ready) 'ready))
            ;; The main VM writes its own (shared) cell while the worker
            ;; is suspended inside the let.
            (setq threads-test--plain 99)
            (channel-send go 'go)
            (should (equal (thread-join worker) 10)))
          ;; Main's value was not clobbered by the worker's binding.
          (should (equal threads-test--plain 99))
          ;; And the skip path ran at least once.
          (should (> (worker-vm-switch-skips) before)))
      (setq threads-test--plain saved))))

;; A worker making a plain symbol void must shadow the shared cell for
;; itself only.  This exercises the "Qunbound is a real value" case of
;; the override lookup (the sentinel is a separate boolean).
(ert-deftest threads-test-isolated-vm-makunbound ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (threads-test--mps-p))
  (let ((saved threads-test--plain))
    (unwind-protect
        (progn
          (setq threads-test--plain 1)
          (should (equal
                   (thread-join
                    (make-thread (lambda ()
                                   (makunbound 'threads-test--plain)
                                   (list (boundp 'threads-test--plain)
                                         (progn (garbage-collect)
                                                (boundp 'threads-test--plain))))
                                 nil nil t))
                   '(nil nil)))
          ;; the worker's void-ness never reached the shared cell
          (should (boundp 'threads-test--plain))
          (should (equal threads-test--plain 1)))
      (setq threads-test--plain saved))))

;; A forwarded C variable (print-length) is stored in current_vm->globals
;; for an isolated VM, so its `let' is VM-local and the stage-5 switch
;; skip must cover it too.
(ert-deftest threads-test-isolated-vm-forwarded-let-across-switch ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (fboundp 'worker-vm-switch-skips))
  (skip-unless (threads-test--mps-p))
  (let ((saved print-length)
        (before (worker-vm-switch-skips))
        (ready (make-channel))
        (go (make-channel)))
    (unwind-protect
        (progn
          (setq print-length nil)
          (let ((worker
                 (make-thread
                  (lambda ()
                    (let ((print-length 3))
                      (channel-send ready 'ready)
                      (channel-receive go)
                      (garbage-collect)
                      print-length))
                  nil nil t)))
            (should (eq (channel-receive ready) 'ready))
            (setq print-length 9)
            (channel-send go 'go)
            (should (equal (thread-join worker) 3)))
          (should (equal print-length 9))
          (should (> (worker-vm-switch-skips) before)))
      (setq print-length saved))))

;; The bytecode interpreter has fast paths that read/write the shared
;; symbol cell directly.  In an isolated VM both must go through the VM
;; override table instead (stage 2 static-audit finding: Bvarref still
;; read the shared cell).
(ert-deftest threads-test-isolated-vm-bytecode ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (threads-test--mps-p))
  (require 'bytecomp)
  (let ((saved threads-test--plain)
        (reader (byte-compile '(lambda () threads-test--plain)))
        (writer (byte-compile '(lambda (v) (setq threads-test--plain v))))
        (ready (make-channel)))
    (unwind-protect
        (progn
          (setq threads-test--plain 'main)
          (should (eq (thread-join
                       (make-thread
                        (lambda ()
                          (funcall writer 'worker)
                          (garbage-collect)
                          (channel-send ready (funcall reader))
                          (funcall reader))
                        nil nil t))
                      'worker))
          (should (eq (channel-receive ready) 'worker))
          ;; Bvarset must not have written the shared cell.
          (should (eq threads-test--plain 'main)))
      (setq threads-test--plain saved))))

;; An isolated thread creating another isolated VM inherits the
;; creator's plain-symbol overrides as a copy (values set in the outer
;; VM are visible in the inner one, and neither leaks to main).
(ert-deftest threads-test-isolated-vm-nested-inherit ()
  (skip-unless (fboundp 'make-thread))
  (skip-unless (fboundp 'vm-main-p))
  (skip-unless (threads-test--mps-p))
  (let ((saved threads-test--plain))
    (unwind-protect
        (progn
          (setq threads-test--plain 'main)
          (should (eq (thread-join
                       (make-thread
                        (lambda ()
                          (setq threads-test--plain 'outer)
                          (thread-join
                           (make-thread (lambda () threads-test--plain)
                                        nil nil t)))
                        nil nil t))
                      'outer))
          (should (eq threads-test--plain 'main)))
      (setq threads-test--plain saved))))

;; The measurement gate found that a worker calling `thread-yield' could
;; reacquire the global lock before the just-woken main thread, so the
;; UI waited for hundreds of milliseconds (p99 > 1 s).  The fix makes a
;; yielding worker wait for the UI when the UI is blocked on the lock.
;; This test proves the wait branch runs: the main thread sleeps (which
;; releases the lock) while an isolated worker holds it in slices and
;; yields; at least one yield has to observe the UI waiting.
(ert-deftest threads-test-ui-priority-handoff ()
  (skip-unless (featurep 'threads))
  (skip-unless (threads-test--mps-p))
  (let ((before (worker-ui-handoffs))
        (waits-before (worker-ui-lock-waits))
        (wait-us-before (worker-ui-lock-wait-us))
        (spin-us-before (worker-ui-lock-spin-us))
        (block-us-before (worker-ui-lock-block-us))
        (end (+ (float-time) 0.2)))
    (let ((worker
           (make-thread
            (lambda ()
              (while (< (float-time) end)
                (let ((slice-end (+ (float-time) 0.002)))
                  (while (< (float-time) slice-end))
                  (thread-yield))))
            nil nil t)))
      (while (< (float-time) end)
        (sleep-for 0.01))
      (thread-join worker)
      (should (> (worker-ui-handoffs) before))
      ;; The handoff flag is only set after the main thread failed to
      ;; take the lock, so the new wait counter must have advanced too.
      (should (> (worker-ui-lock-waits) waits-before))
      (should (> (worker-ui-lock-wait-us) wait-us-before))
      ;; The max is a single wait, so it is positive once any wait
      ;; happened and never exceeds the cumulative total.
      (should (> (worker-ui-lock-wait-max-us) 0))
      (should (<= (worker-ui-lock-wait-max-us) (worker-ui-lock-wait-us)))
      (should (<= (worker-ui-lock-block-max-us) (worker-ui-lock-block-us)))
      ;; Spin and block are a split of the same wait, so their combined
      ;; delta must advance whenever the total wait does.  Which one
      ;; grows depends on whether the 20-try poll or the mutex fallback
      ;; won in this particular run.
      (should (> (+ (- (worker-ui-lock-spin-us) spin-us-before)
                    (- (worker-ui-lock-block-us) block-us-before))
                 0)))))

;;; thread-tests.el ends here
