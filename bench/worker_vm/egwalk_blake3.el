;;; egwalk_blake3.el --- BLAKE3 official test vectors  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 108.  `crdt--blake3' against the
;; official BLAKE3 test vectors (first 32 bytes of each XOF
;; output; input pattern byte i%251).  Lengths span empty,
;; block edges (63/64/65), chunk edges (1023/1024/1025),
;; and multi-chunk trees (2048, 4096, 102400).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun b3--input (n)
  (let ((s (string-to-unibyte (make-string n 0))))
    (dotimes (i n s)
      (aset s i (% i 251)))))

(dolist (case '(;; (LEN . EXPECTED-HEX-32B)
                (0 . "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
                (1 . "2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213")
                (2 . "7b7015bb92cf0b318037702a6cdd81dee41224f734684c2c122cd6359cb1ee63")
                (3 . "e1be4d7a8ab5560aa4199eea339849ba8e293d55ca0a81006726d184519e647f")
                (63 . "e9bc37a594daad83be9470df7f7b3798297c3d834ce80ba85d6e207627b7db7b")
                (64 . "4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98")
                (65 . "de1e5fa0be70df6d2be8fffd0e99ceaa8eb6e8c93a63f2d8d1c30ecb6b263dee")
                (1023 . "10108970eeda3eb932baac1428c7a2163b0e924c9a9e25b35bba72b28f70bd11")
                (1024 . "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7")
                (1025 . "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444")
                (2048 . "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a")
                (4096 . "015094013f57a5277b59d8475c0501042c0b642e531b0a1c8f58d2163229e969")
                (102400 . "bc3e3d41a1146b069abffad3c0d44860cf664390afce4d9661f7902e7943e085")))
  (egr--check (format "blake3-len-%d" (car case)) (cdr case)
              (crdt--blake3 (b3--input (car case)))))

(princ (format "CRDT|blake3|vectors=%d|bad=%d\n" 13 egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
