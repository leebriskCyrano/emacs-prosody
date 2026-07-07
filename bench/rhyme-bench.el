;;; rhyme-bench.el --- Benchmark rhyme.el against the Chicago corpus -*- lexical-binding: t; -*-

;; Usage: emacs -Q --batch -l bench/rhyme-bench.el
;; Requires bench/data/rhymedata (run bench/fetch-rhyme.sh first).
;;
;; The Chicago Rhyming Poetry Corpus (Reddy & Sonderegger) annotates
;; ~11,600 stanzas of public-domain English poetry with rhyme schemes
;; over their line-end words.  We feed each stanza's end-words to
;; rhyme.el's grouping and compare the resulting partition of lines
;; with the gold scheme:
;;   1. pairwise precision/recall/F1 over same-group line pairs
;;   2. exact scheme match per stanza
;; scored for perfect-only detection and for the full `rhyme-kinds'
;; default (slant and eye rhymes attached).  The corpus is mostly
;; historical verse, so pronunciation drift ("love"/"prove") shows up
;; as recall for the slant pass.

(require 'cl-lib)

(defvar rhyme-bench--root
  (file-name-directory (directory-file-name
                        (file-name-directory load-file-name))))

(add-to-list 'load-path rhyme-bench--root)
(require 'rhyme)

(defun rhyme-bench--stanzas (file)
  "Parse FILE (a .pgold), returning a list of (WORDS . SCHEME).
WORDS is a list of end-word strings; SCHEME a list of integers, the
stanza-independent gold rhyme scheme."
  (let (stanzas)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (while (re-search-forward "^POEM[0-9]+ \\(.+\\)$" nil t)
        (let ((words (split-string (match-string 1))))
          (forward-line 1)
          (when (looking-at "^\\([0-9][0-9 ]*\\)$")
            (let ((scheme (mapcar #'string-to-number
                                  (split-string (match-string 1)))))
              (when (= (length words) (length scheme))
                (push (cons words scheme) stanzas)))))))
    (nreverse stanzas)))

(defun rhyme-bench--ours (words)
  "Run rhyme.el's grouping on WORDS as if they ended successive lines."
  (with-temp-buffer
    (dolist (w words)
      (insert w "\n"))
    (mapcar #'rhyme--ending-group
            (rhyme--assign-groups (rhyme--line-endings)))))

(defun rhyme-bench--score (stanzas)
  "Score the current rhyme settings over STANZAS.
Returns a plist with pairwise :precision :recall :f1 and :exact."
  (let ((tp 0) (fp 0) (fn 0)
        (n-exact 0) (n-stanzas 0))
    (pcase-dolist (`(,words . ,gold) stanzas)
      (let* ((ours (rhyme-bench--ours words))
             (n (length gold))
             (exact t))
        (cl-incf n-stanzas)
        (dotimes (i n)
          (cl-loop
           for j from (1+ i) below n
           for gold-same = (eql (nth i gold) (nth j gold))
           for ours-same = (and (nth i ours) (nth j ours)
                                (eql (nth i ours) (nth j ours)))
           do (cond ((and gold-same ours-same) (cl-incf tp))
                    (ours-same (cl-incf fp) (setq exact nil))
                    (gold-same (cl-incf fn) (setq exact nil)))))
        (when exact (cl-incf n-exact))))
    (let* ((precision (if (zerop (+ tp fp)) 0.0 (/ (float tp) (+ tp fp))))
           (recall (if (zerop (+ tp fn)) 0.0 (/ (float tp) (+ tp fn))))
           (f1 (if (zerop (+ precision recall)) 0.0
                 (/ (* 2 precision recall) (+ precision recall)))))
      (list :precision precision :recall recall :f1 f1
            :exact (/ (float n-exact) n-stanzas)))))

(defun rhyme-bench-run ()
  (prosody-dict-load)
  (let* ((file (expand-file-name "bench/data/rhymedata/all.pgold"
                                 rhyme-bench--root))
         (stanzas (rhyme-bench--stanzas file)))
    (princ (format "stanzas:          %d\n" (length stanzas)))
    (pcase-dolist (`(,label . ,kinds)
                   '(("perfect only   " . (perfect))
                     ("+ slant and eye" . (perfect assonance consonance eye))))
      (let* ((rhyme-kinds kinds)
             (s (rhyme-bench--score stanzas)))
        (princ (format "%s:  P %.1f%%  R %.1f%%  F1 %.1f%%  exact %.1f%%\n"
                       label
                       (* 100 (plist-get s :precision))
                       (* 100 (plist-get s :recall))
                       (* 100 (plist-get s :f1))
                       (* 100 (plist-get s :exact))))))))

(rhyme-bench-run)
;;; rhyme-bench.el ends here
