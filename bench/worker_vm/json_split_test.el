;;; json_split_test.el --- check json--split-result-array -*- lexical-binding: t; -*-
;;
;;   taskset -c 6 ./src/emacs -Q --batch -l bench/worker_vm/json_split_test.el
;;
;; The C splitter behind `EB_PARSE=c' (section 33) must report the same
;; chunk boundaries as the Elisp scanner, and the chunks must reassemble
;; into the original `result' array.  This bench is a correctness check,
;; not a timing one.

(require 'cl-lib)

(defconst jst--limit 8192)

(defun jst--symbol (i)
  (list :name (format "function_%03d" i)
        :kind 12
        :range (list :start (list :line i :character 0)
                     :end (list :line i :character 3))))

(defun jst--body (n)
  (json-serialize (list :jsonrpc "2.0" :id 1
                        :result (vconcat (cl-loop for i below n
                                                  collect (jst--symbol i))))
                  :null-object nil :false-object :json-false))

(defun jst--parse (text)
  (json-parse-string text :object-type 'plist
                     :null-object nil :false-object :json-false))

(defun jst--check (tag body limit)
  (let ((loc (json--split-result-array body limit)))
    (princ (format "JST|%s|bytes=%d|chunks=%S\n"
                   tag (length body) (and loc (length (nth 2 loc)))))
    (if (not loc)
        (princ (format "JST|%s|no-array\n" tag))
      (let* ((open (nth 0 loc))
             (close (nth 1 loc))
             (chunks (nth 2 loc))
             (acc nil)
             (maxw 0)
             (over 0))
        (dolist (ch chunks)
          (let* ((w (- (cdr ch) (car ch)))
                 (text (concat "[" (substring body (car ch) (cdr ch)) "]")))
            (setq maxw (max maxw w))
            ;; A chunk may exceed LIMIT only when it holds one element.
            (when (> w limit)
              (unless (= (length (jst--parse text)) 1)
                (cl-incf over)))
            (setq acc (nconc acc (append (jst--parse text) nil)))))
        (let* ((whole (plist-get (jst--parse body) :result))
               (head (substring body 0 (1+ open)))
               (tail (substring body close))
               (empty (plist-get (jst--parse (concat head "]" tail)) :result)))
          (princ (format
                  (concat "JST|%s|same=%S|prefix-empty=%S|max=%d|"
                          "over-multi=%d\n")
                  tag (equal (vconcat acc) whole)
                  (and (vectorp empty) (zerop (length empty)))
                  maxw over)))))))

(jst--check "70k" (jst--body 320) jst--limit)
(jst--check "nolimit" (jst--body 320) 0)
(jst--check "small" (jst--body 20) 100)
(jst--check "empty" "{\"id\":1,\"result\":[]}" jst--limit)
(jst--check "noresult" "{\"id\":1,\"error\":{\"message\":\"x\"}}" jst--limit)
(jst--check "string-value" "{\"a\":\"result:\",\"result\":[1,2]}" jst--limit)
(jst--check "nested" "{\"result\":[{\"result\":[1,2]},3]}" jst--limit)
(jst--check "bool" "{\"result\":[true,false,null]}" jst--limit)
;; The helper only accepts unibyte input; a multibyte string is nil.
(princ (format "JST|multibyte|%S\n"
               (json--split-result-array
                (string-to-multibyte "{\"result\":[\"e\"]}") jst--limit)))
(princ "JST done\n")

;;; json_split_test.el ends here
