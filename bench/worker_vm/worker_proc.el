;;; worker_proc.el --- minimal decode worker as a separate process  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 39.  Section 38 showed that a collection's price
;; is the process's loaded Lisp graph, so the worker has to be a process
;; that loads little rather than a second VM in the UI process.  This
;; file builds the smallest such worker and measures two things:
;;
;;   * what the worker's own collections cost under a sustained decode
;;     stream (it loads json.c's Lisp interface and nothing else);
;;   * what the UI stand-in sees across the boundary: ack gaps and how
;;     many collections it runs while the burst is in flight.
;;
;; Transport is a Unix socket and fixed frames, so that neither side
;; pays a JSON encoder for the reply.  A request is 8 bytes and stands
;; for an eglot request such as hover: the worker decodes a fixed 4.9 KB
;; document per request, which models the reply being decoded.  A real
;; protocol would also carry the decoded data back, and the UI would
;; then rebuild the graph; `PC_ALLOC' makes the client allocate and drop
;; that much Lisp per reply, so section 41 can measure whether the
;; collection comes back to the UI.  With PW_RETURN=raw the worker sends
;; the document itself instead, and PC_CONSUME chooses between parsing
;; it in full, scanning out only the retained fields, and dropping it
;; (section 42).
;;
;; Frame:  u32 id, u32 length, payload.
;;   request   id >= 1, empty payload; decode one document
;;   ack       id echoed, payload = u32 decode_cpu_us, u32 digest
;;   stat      id 0, empty payload; reply is id 0 with a text payload
;;   quit      id #xffffffff, empty payload
;;
;; Env: PW_MODE=serve|client, PW_SOCK, PW_N (default 64),
;;      PW_W (window, default 8), PW_PRELOAD=eglot,
;;      PW_ITEMS/PW_DETAIL (document shape), PW_RETURN=raw|compact,
;;      PC_ALLOC, PC_CONSUME=full|filtered|compact (section 42).
;;
;;   emacs -Q --batch -l bench/worker_vm/worker_proc.el

;;; Code:

(defconst pw--sock (getenv "PW_SOCK"))
(defconst pw--items (string-to-number (or (getenv "PW_ITEMS") "40")))
(defconst pw--detail-len (string-to-number (or (getenv "PW_DETAIL") "60")))
(defconst pw--doc
  (let ((items nil))
    (dotimes (i pw--items)
      (push (format "{\"k%d\":{\"name\":\"symbol-%d\",\"kind\":%d,\"detail\":\"%s\"}}"
                    i i (+ i 5) (make-string pw--detail-len ?d))
            items))
    (concat "[" (mapconcat #'identity (nreverse items) ",") "]")))
;; 40 elements of 60-character detail: the digest is 100.
(defconst pw--doc-bytes (string-to-unibyte pw--doc))

(defun pw--u32 (n)
  (unibyte-string (logand n #xff) (logand (ash n -8) #xff)
                  (logand (ash n -16) #xff) (logand (ash n -24) #xff)))

(defun pw--get-u32 (s pos)
  (logior (aref s pos)
          (ash (aref s (+ pos 1)) 8)
          (ash (aref s (+ pos 2)) 16)
          (ash (aref s (+ pos 3)) 24)))

(defun pw--send (proc id payload)
  (process-send-string
   proc (concat (pw--u32 id) (pw--u32 (string-bytes payload)) payload)))

(defun pw--dispatch (acc proc handle)
  "Consume complete frames from ACC, calling HANDLE for each.
Return the bytes not yet forming a complete frame."
  (let ((len (length acc))
        (pos 0)
        (more t))
    (while (and more (>= (- len pos) 8))
      (let* ((id (pw--get-u32 acc pos))
             (n (pw--get-u32 acc (+ pos 4))))
        (if (< (- len pos) (+ 8 n))
            (setq more nil)
          (funcall handle proc id (substring acc (+ pos 8) (+ pos 8 n)))
          (setq pos (+ pos 8 n)))))
    (substring acc pos)))

(defvar pw--feed-busy 0
  "Times a filter was entered while a dispatch for it was running.")

(defun pw--feed (proc chunk handle)
  "Dispatch CHUNK frames from PROC's input stream, queuing re-entries.
On this build a filter can be re-entered while HANDLE runs: the client
parses a 67 KB reply inside its filter, and more acks arrive meanwhile.
Dispatching the re-entered chunk against the accumulator as it stood
before the outer dispatch counts every frame in it twice, which is
what the raw-reply arms showed (85 replies for 40 sent, with the byte
count exact).  Queue the chunk instead and let the outer call drain
the queue; `pw--feed-busy' counts the re-entries as evidence."
  (when (process-get proc 'busy)
    (setq pw--feed-busy (1+ pw--feed-busy)))
  (process-put proc 'queue (append (process-get proc 'queue) (list chunk)))
  (unless (process-get proc 'busy)
    (process-put proc 'busy t)
    (unwind-protect
        (while (process-get proc 'queue)
          (let ((c (car (process-get proc 'queue))))
            (process-put proc 'queue (cdr (process-get proc 'queue)))
            (process-put proc 'acc
                         (pw--dispatch (concat (or (process-get proc 'acc) "")
                                                 c)
                                       proc handle))))
      (process-put proc 'busy nil))))

(defun pw--cpu-us ()
  (round (* 1e6 (float-time (get-internal-run-time)))))

;;;; Server

(defvar pw--replies 0)
(defvar pw--recv-bytes 0
  "Total frame bytes received; diagnostics for dispatch accounting.")
(defvar pw--cpu-us 0)
(defvar pw--max-cpu-us 0)
(defvar pw--digest 0)
(defvar pw--ev0 (car (igc--gc-events)))
(defvar pw--sc0 (igc--scan-counts))
(defvar pw--ev-refs nil
  "References scanned by each collection completed inside a reply.")

(defun pw--pct (xs q)
  (let ((s (sort (copy-sequence xs) #'<)))
    (nth (min (1- (length s)) (round (* q (1- (length s))))) s)))
(defvar pw--t0 (pw--cpu-us))

(defun pw--srv-handle (proc id payload)
  (cond
   ((= id #xffffffff)
    (kill-emacs 0))
   ((and (= id 0) (= (length payload) 0))
    (let* ((st (igc--gc-events))
           (sc (igc--scan-counts))
           (ring (cdr st))
           (start (max 0 (- pw--ev0 (- (car st) (length ring)))))
           (evs (nthcdr start ring))
           (durs (mapcar (lambda (e) (- (nth 1 e) (nth 0 e))) evs)))
      (pw--send proc 0
                (format (concat "S|replies=%d|cpu_us=%d|max_cpu_us=%d|"
                                "digest=%d|events=%d|refs=%d|objs=%d|"
                                "bytes=%d|coll_ms=%.3f|coll_max_ms=%.3f|"
                                "refs-p50=%d|refs-min=%d|refs-max=%d|"
                                "up_us=%d|recv=%d|feedbusy=%d")
                        pw--replies pw--cpu-us pw--max-cpu-us pw--digest
                        (length evs) (nth 0 sc) (nth 1 sc) (nth 2 sc)
                        (* 1000.0 (apply #'+ durs))
                        (* 1000.0 (if durs (apply #'max durs) 0.0))
                        (if pw--ev-refs (pw--pct pw--ev-refs 0.5) 0)
                        (if pw--ev-refs (apply #'min pw--ev-refs) 0)
                        (if pw--ev-refs (apply #'max pw--ev-refs) 0)
                        (- (pw--cpu-us) pw--t0)
                        pw--recv-bytes pw--feed-busy))))
   (t
    (let* ((e0 (car (igc--gc-events)))
           (s0 (igc--scan-counts))
           (t0 (pw--cpu-us))
           (res (json-parse-string pw--doc-bytes :object-type 'plist
                                   :null-object nil :false-object :json-false))
           (cpu (- (pw--cpu-us) t0))
           (e1 (car (igc--gc-events)))
           (s1 (igc--scan-counts))
           (k (- e1 e0))
           (dig (+ (length res)
                   (length (plist-get (plist-get (aref res 0) :k0)
                                      :detail)))))
      (when (> k 0)
        (push (/ (- (nth 0 s1) (nth 0 s0)) k) pw--ev-refs))
      (setq pw--replies (1+ pw--replies)
            pw--cpu-us (+ pw--cpu-us cpu)
            pw--max-cpu-us (max pw--max-cpu-us cpu)
            pw--digest dig)
      ;; PW_RETURN=raw appends the document itself after the header, so
      ;; section 42 can measure a client that parses it, filters it, or
      ;; drops it.  PW_RETURN=compact sends only the (name, kind) pairs
      ;; a DocumentSymbol handler keeps, one "NAME\tKIND\n" line each:
      ;; the worker does the filtering, the UI never sees the 67 KB.
      ;; The ack-only form is the default (sections 39, 41).
      (pw--send proc id (concat (pw--u32 cpu) (pw--u32 dig)
                                (cond ((equal (getenv "PW_RETURN") "raw")
                                       pw--doc-bytes)
                                      ((equal (getenv "PW_RETURN") "compact")
                                       ;; Unibyte, like pw--doc-bytes: concat
                                       ;; with the unibyte header must not
                                       ;; expand header bytes >= 128 into
                                       ;; multibyte characters.
                                       (string-to-unibyte
                                        (mapconcat
                                         (lambda (i)
                                           (let* ((obj (plist-get (aref res i)
                                                                (intern (format ":k%d" i))))
                                                  (name (plist-get obj :name))
                                                  (kind (plist-get obj :kind)))
                                             (format "%s\t%d\n" name kind)))
                                         (number-sequence 0 (1- (length res)))
                                         "")))
                                      (t ""))))))))

(defun pw--srv-filter (proc chunk)
  (setq pw--recv-bytes (+ pw--recv-bytes (length chunk)))
  (pw--feed proc chunk #'pw--srv-handle))

(defun pw--serve ()
  (ignore-errors (delete-file pw--sock))
  (make-network-process :name "pw-srv" :server t :family 'local
                        :service pw--sock :coding 'binary
                        :filter #'pw--srv-filter :noquery t)
  (while t
    (accept-process-output nil 0.05)))

;;;; Client

(defvar pc--n (string-to-number (or (getenv "PW_N") "64")))
(defvar pc--w (string-to-number (or (getenv "PW_W") "8")))
(defvar pc--alloc (string-to-number (or (getenv "PC_ALLOC") "0"))
  "Bytes of Lisp allocated and dropped per reply, modelling a handler.
Section 39's client allocated nothing, so it could not collect.  With a
non-zero value the client builds a graph of roughly this size for each
ack and drops it, which is what `eglot--document-symbols' does with a
reply.  The meter then says whether the collection comes back.")
(defvar pc--consume (or (getenv "PC_CONSUME") "")
  "How the client uses a raw reply body: \"\" drop, \"full\" parse it,
\"filtered\" scan out only the fields a DocumentSymbol handler keeps.
Section 42.  Requires PW_RETURN=raw on the worker.")
(defvar pc--expected-digest (+ pw--items pw--detail-len)
  "Digest a correct parse produces: item count plus first detail length.")
(defvar pc--kept-count 0)
(defvar pc--kept-sum 0)
(defvar pc--retained nil
  "The transformed reply the client keeps, as (NAME . KIND) pairs.
Both the full and the filtered consumer reduce a reply to this form,
which is what `eglot--imenu-DocumentSymbol' keeps of a DocumentSymbol
besides its range and children, neither of which the fixture carries.")
(defvar pc--frames nil)
(defvar pc--sent 0)
(defvar pc--acked 0)
(defvar pc--bad 0)
(defvar pc--stat nil)
(defvar pc--ack-times nil)
(defvar pc--worker-ms nil)
(defvar pc--t0 nil)
(defvar pc--ui0 nil)
(defvar pc--evstate nil)
(defvar pc--evsamples nil)

(defun pc--churn (nbytes)
  "Allocate and drop roughly NBYTES of conses.
A cons is 16 bytes on this build, so NBYTES/16 conses model a decoded
reply's tree: many small objects in one generation, dropped at once.
`make-list' does the allocation in C, like the parser would, rather than
charging a Lisp loop for it."
  (make-list (/ nbytes 16) 'pad))

(defun pc--consume-full (text)
  "Parse TEXT as `jsonrpc--json-read' would, then keep only the handler's form.
Returns (NAME . KIND) pairs and drops the rest of the graph, exactly
the allocation a real handler performs after the parse."
  (let* ((res (json-parse-string text :object-type 'plist
                                 :null-object nil :false-object :json-false))
         (acc nil)
         (sum 0))
    (dotimes (i (length res))
      (let* ((obj (plist-get (aref res i) (intern (format ":k%d" i))))
             (name (plist-get obj :name))
             (kind (plist-get obj :kind)))
        (push (cons name kind) acc)
        (setq sum (+ sum kind (length name)))))
    (setq pc--kept-count (length acc)
          pc--kept-sum sum)
    acc))

(defun pc--consume-filtered (text)
  "Scan TEXT for name/kind pairs without building the reply graph.
The fixture's names carry no escapes, so the next quote closes a name;
a general consumer would need the same care `json.c' takes, and that
care is the point: skipping is cheaper than building, but it is a
schema-aware reader, not a parser."
  (let ((pos 0)
        (acc nil)
        (sum 0))
    (while (string-match "\"name\":\"" text pos)
      (let* ((beg (match-end 0))
             (end (string-match "\"" text beg))
             (name (substring text beg end)))
        (unless (string-match "\"kind\":" text end)
          (error "pc--consume-filtered: kind missing"))
        (let* ((kbeg (match-end 0))
               (kend (string-match "[^0-9-]" text kbeg))
               (kind (string-to-number (substring text kbeg kend))))
          (push (cons name kind) acc)
          (setq sum (+ sum kind (length name))
                pos kend))))
    (setq pc--kept-count (length acc)
          pc--kept-sum sum)
    acc))

(defun pc--consume-compact (text)
  "Build the retained pairs from a compact NAME\\tKIND payload.
The worker extracted these fields from its decoded reply; the client
allocates the line strings and the pairs, which is the retained form
and nothing else.  Names in the fixture carry no tab or newline."
  (let ((acc nil)
        (sum 0))
    (dolist (line (split-string text "\n" t))
      (let* ((tab (string-match "\t" line))
             (name (substring line 0 tab))
             (kind (string-to-number (substring line (1+ tab)))))
        (push (cons name kind) acc)
        (setq sum (+ sum kind (length name)))))
    (setq pc--kept-count (length acc)
          pc--kept-sum sum)
    acc))

(defun pc--evsample-poll ()
  (let* ((s (igc--scan-totals))
         (st pc--evstate)
         (d (- (aref s 0) (aref st 0))))
    (when (> d 0)
      (push (vector d (- (aref s 1) (aref st 1))
                    (- (aref s 2) (aref st 2)))
            pc--evsamples)
      (setq pc--evstate s))))

(defun pc--pump (proc)
  (while (and (< pc--sent pc--n) (< (- pc--sent pc--acked) pc--w))
    (process-send-string proc (aref pc--frames pc--sent))
    (setq pc--sent (1+ pc--sent))))

(defun pc--handle (proc id payload)
  (cond
   ((= id 0)
    (setq pc--stat payload))
   (t
    (push (/ (pw--get-u32 payload 0) 1000.0) pc--worker-ms)
    (push (float-time) pc--ack-times)
    (unless (= (pw--get-u32 payload 4) pc--expected-digest)
      (setq pc--bad (1+ pc--bad)))
    (when (> pc--alloc 0)
      (pc--churn pc--alloc))
    (unless (equal pc--consume "")
      (setq pc--retained
            (pcase pc--consume
              ("full" (pc--consume-full (substring payload 8)))
              ("compact" (pc--consume-compact (substring payload 8)))
              (_ (pc--consume-filtered (substring payload 8)))))
      (unless (= pc--kept-count pw--items)
        (setq pc--bad (1+ pc--bad))))
    (when (or (> pc--alloc 0) (not (equal pc--consume "")))
      (pc--evsample-poll))
    (setq pc--acked (1+ pc--acked))
    (when (< pc--sent pc--n)
      (pc--pump proc)))))

(defun pc--filter (proc chunk)
  (pw--feed proc chunk #'pc--handle))

(defun pc--pct (sorted q)
  (nth (min (1- (length sorted))
            (round (* q (1- (length sorted)))))
       sorted))

(defun pc--gaps ()
  (let ((prev nil)
        (gaps nil))
    (dolist (now (reverse pc--ack-times))
      (when prev
        (push (* 1000.0 (- now prev)) gaps))
      (setq prev now))
    (nreverse gaps)))

(defun pc--report (wall)
  (let* ((gaps (pc--gaps))
         (sorted (sort (copy-sequence gaps) #'<))
         (wms (sort (copy-sequence pc--worker-ms) #'<))
         (slow 0)
         (ui1 (list (car (igc--gc-events)) (igc--scan-counts)))
         (nev (- (car ui1) (car pc--ui0)))
         (ring (cdr (igc--gc-events)))
         (durs (mapcar (lambda (e) (* 1000.0 (- (nth 1 e) (nth 0 e))))
                       (if (> nev 0)
                           (last ring (min nev (length ring)))
                         nil)))
         (dsort (sort (copy-sequence durs) #'<))
         (refs (sort (mapcar (lambda (v) (aref v 0)) pc--evsamples) #'<))
         (bytes (sort (mapcar (lambda (v) (aref v 2)) pc--evsamples) #'<)))
    (dolist (g gaps)
      (when (> g 16.0)
        (setq slow (1+ slow))))
    (princ (format (concat "PW|burst|n=%d|w=%d|alloc=%d|consume=%s|"
                           "kept=%d|keptsum=%d|feedbusy=%d|wall=%.1f|first=%.1f|"
                           "gap-min=%.2f|gap-p50=%.2f|gap-p95=%.2f|"
                           "gap-max=%.2f|slow=%d|bad=%d\n")
                   pc--n pc--w pc--alloc pc--consume
                   pc--kept-count pc--kept-sum pw--feed-busy wall
                   (if pc--ack-times
                       (* 1000.0 (- (car pc--ack-times) pc--t0))
                     0.0)
                   (if gaps (apply #'min gaps) 0.0)
                   (if gaps (pc--pct sorted 0.5) 0.0)
                   (if gaps (pc--pct sorted 0.95) 0.0)
                   (if gaps (apply #'max gaps) 0.0)
                   slow pc--bad))
    (princ (format (concat "PW|ui|events=%d|refs=%d|objs=%d|"
                           "coll-ms=%.1f|coll-p50=%.2f|coll-max=%.2f\n")
                   nev
                   (- (nth 0 (nth 1 ui1)) (nth 0 (nth 1 pc--ui0)))
                   (- (nth 1 (nth 1 ui1)) (nth 1 (nth 1 pc--ui0)))
                   (apply #'+ durs)
                   (if durs (pc--pct dsort 0.5) 0.0)
                   (if durs (apply #'max durs) 0.0)))
    (when (or (> pc--alloc 0) (not (equal pc--consume "")))
      (princ (format (concat "PW|client-colls|samples=%d|refs-p50=%d|"
                             "refs-min=%d|refs-max=%d|bytes-p50=%.1f\n")
                     (length refs)
                     (if refs (pc--pct refs 0.5) 0)
                     (if refs (car refs) 0)
                     (if refs (car (last refs)) 0)
                     (if bytes (/ (pc--pct bytes 0.5) 1048576.0) 0.0))))
    (princ (format (concat "PW|worker-decode|n=%d|total=%.2f|"
                           "p50=%.2f|p95=%.2f|max=%.2f\n")
                   (length wms) (apply #'+ wms)
                   (if wms (pc--pct wms 0.5) 0.0)
                   (if wms (pc--pct wms 0.95) 0.0)
                   (if wms (apply #'max wms) 0.0)))))

(defun pw--client ()
  (when (equal (getenv "PW_PRELOAD") "eglot")
    (require 'eglot))
  (setq pc--frames (make-vector pc--n nil))
  (dotimes (i pc--n)
    (aset pc--frames i (concat (pw--u32 (1+ i)) (pw--u32 0))))
  (when (fboundp 'igc--collect)
    (igc--collect))
  (setq pc--ui0 (list (car (igc--gc-events)) (igc--scan-counts))
        pc--evstate (igc--scan-totals)
        pc--evsamples nil)
  (setq pc--t0 (float-time))
  (let ((proc (make-network-process :name "pw-cli" :family 'local
                                    :service pw--sock :coding 'binary
                                    :filter #'pc--filter :noquery t)))
    (pc--pump proc)
    (let ((deadline (+ (float-time) 120.0)))
      (while (and (< pc--acked pc--n) (< (float-time) deadline))
        (accept-process-output proc 0.05)))
    (let ((wall (* 1000.0 (- (float-time) pc--t0))))
      (pc--report wall)
      (process-send-string proc (concat (pw--u32 0) (pw--u32 0)))
      (let ((deadline (+ (float-time) 10.0)))
        (while (and (null pc--stat) (< (float-time) deadline))
          (accept-process-output proc 0.05)))
      (princ (format "PW|worker|%s\n" (or pc--stat "stat-timeout")))
      (process-send-string proc (concat (pw--u32 #xffffffff) (pw--u32 0)))
      (accept-process-output proc 0.2))
    (kill-emacs (if (and (zerop pc--bad) pc--stat) 0 1))))

;;;; Entry

(pcase (getenv "PW_MODE")
  ("serve" (pw--serve))
  ("client" (pw--client))
  (_ (error "Set PW_MODE to serve or client")))

;;; worker_proc.el ends here
