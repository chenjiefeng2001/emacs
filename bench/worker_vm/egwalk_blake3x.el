;;; egwalk_blake3x.el --- BLAKE3 keyed/derive/XOF modes  -*- lexical-binding: t; -*-
;;
;; WORKER_VM.md section 109.  `crdt--blake3-xof' keyed,
;; derive-key, and extended-output modes against expected
;; values produced by the independent Python blake3 module
;; (which itself matches the official vectors, section 108).

(require 'cl-lib)

(defvar egr--bad 0)

(defun egr--check (name expected actual)
  (unless (equal expected actual)
    (setq egr--bad (1+ egr--bad))
    (princ (format "CRDT|FAIL|%s\n" name))))

(defun b3x--hex (s)
  (mapconcat (lambda (b) (format "%02x" b)) (string-to-list s) ""))

(defun b3x--input (n)
  (let ((s (string-to-unibyte (make-string n 0))))
    (dotimes (i n s) (aset s i (% i 251)))))

(defconst b3x--key "whats the Elvish word for friend")
(defconst b3x--ctx "BLAKE3 2019-12-27 16:29:52 test vectors context")

(dolist (case '((0 . "92b2b75604ed3c761f9d6f62392c8a9227ad0ea3f09573e783f1498a4ed60d26")
                (1 . "6d7878dfff2f485635d39013278ae14f1454b8c0a3a2d34bc1ab38228a80c95b")
                (1024 . "75c46f6f3d9eb4f55ecaaee480db732e6c2105546f1e675003687c31719c7ba4")
                (1025 . "357dc55de0c7e382c900fd6e320acc04146be01db6a8ce7210b7189bd664ea69")))
  (egr--check (format "blake3-keyed-%d" (car case)) (cdr case)
              (b3x--hex (crdt--blake3-xof (b3x--input (car case)) nil
                                         b3x--key nil))))

(dolist (case '((0 . "2cc39783c223154fea8dfb7c1b1660f2ac2dcbd1c1de8277b0b0dd39b7e50d7d")
                (1 . "b3e2e340a117a499c6cf2398a19ee0d29cca2bb7404c73063382693bf66cb06c")
                (1024 . "7356cd7720d5b66b6d0697eb3177d9f8d73a4a5c5e968896eb6a689684302706")
                (1025 . "effaa245f065fbf82ac186839a249707c3bddf6d3fdda22d1b95a3c970379bcb")))
  (egr--check (format "blake3-derive-%d" (car case)) (cdr case)
              (b3x--hex (crdt--blake3-xof (b3x--input (car case)) nil
                                         nil b3x--ctx))))

(dolist (case '((0 . "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262e00f03e7b69af26b7faaf09fcd333050338ddfe085b8cc869ca98b206c08243a26f5487789e8f660afe6c99ef9e0c52b92e7393024a80459cf91f476f9ffdbda7001c22e159b402631f277ca96f2defdf1078282314e763699a31c5363165421cce14d30f8a03e49")
                (1025 . "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444f4c4a22b4b399155358a994e52bf255de60035742ec71bd08ac275a1b51cc6bfe332b0ef84b409108cda080e6269ed4b3e2c3f7d722aa4cdc98d16deb554e5627be8f955c98e1d5f9565a9194cad0c4285f93700062d9595adb992ae68ff12800ab67afea516f221")))
  (egr--check (format "blake3-xof136-%d" (car case)) (cdr case)
              (b3x--hex (crdt--blake3-xof (b3x--input (car case)) 136))))

(let ((s (b3x--input 100)))
  (egr--check "blake3-xof-default-eq" (crdt--blake3 s)
              (b3x--hex (crdt--blake3-xof s))))

(princ (format "CRDT|blake3x|bad=%d\n" egr--bad))
(princ (format "CRDT|done|bad=%d\n" egr--bad))
