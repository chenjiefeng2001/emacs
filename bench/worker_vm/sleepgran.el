;;; sleepgran.el --- how fine-grained is a "wait 1 ms" in this build -*- lexical-binding: t; -*-
;;
;;   taskset -c 6 ./src/emacs -Q --batch -l bench/worker_vm/sleepgran.el

(require 'cl-lib)

(defun sg--stats (times)
  (let* ((s (sort (copy-sequence times) #'<))
         (n (length s)))
    (format "p50=%.3f|p90=%.3f|max=%.3f" (nth (floor (* n 0.5)) s)
            (nth (floor (* n 0.9)) s) (car (last s)))))

(dolist (kind '(sleep-for sit-for accept-process-output thread-yield))
  (let ((times nil))
    (dotimes (_ 200)
      (let ((t0 (float-time)))
        (pcase kind
          ('sleep-for (sleep-for 0.001))
          ('sit-for (sit-for 0.001))
          ('accept-process-output (accept-process-output nil 0.001))
          ('thread-yield (thread-yield)))
        (push (* 1000.0 (- (float-time) t0)) times)))
    (princ (format "SG|%s|%s\n" kind (sg--stats times)))))

(princ "SLEEPGRAN done\n")

;;; sleepgran.el ends here
