;;; bench.el --- Benchmark scansion.el against For Better For Verse -*- lexical-binding: t; -*-

;; Usage: emacs -Q --batch -l bench/bench.el
;; Requires bench/data/for_better_for_verse (run bench/fetch.sh first).
;;
;; The 4B4V corpus marks each line with a `real' attribute: the expert's
;; actual scansion, one +/- per syllable.  We compare:
;;   1. syllable-count accuracy (did we find the right number of nuclei?)
;;   2. per-syllable stress accuracy, on count-matched lines only
;;   3. per-line exact match
;; plus a naive always-iambic baseline for context.  Note the gold data
;; records *metrical position* (with promotion/demotion); scansion.el
;; currently reports lexical stress, so a systematic gap is expected.

(require 'cl-lib)
(require 'xml)

(defvar scansion-bench--root
  (file-name-directory (directory-file-name
                        (file-name-directory load-file-name))))

(load (expand-file-name "scansion.el" scansion-bench--root) nil t)

(defun scansion-bench--parse-file (file)
  (with-temp-buffer
    (insert-file-contents file)
    (if (fboundp 'libxml-parse-xml-region)
        (libxml-parse-xml-region (point-min) (point-max))
      (car (xml-parse-region (point-min) (point-max))))))

(defun scansion-bench--node-text (node)
  "Text content of NODE, skipping <note> subtrees."
  (cond ((stringp node) node)
        ((not (consp node)) "")
        ((memq (car node) '(note comment)) "")
        (t (mapconcat #'scansion-bench--node-text (cddr node) ""))))

(defun scansion-bench--lines (node)
  "Collect (TEXT . REAL) for every <l> element under NODE."
  (let (acc)
    (cl-labels ((walk (n)
                  (when (and (consp n) (symbolp (car n)))
                    (if (eq (car n) 'l)
                        (let ((real (cdr (assq 'real (cadr n))))
                              (text (string-trim
                                     (replace-regexp-in-string
                                      "[ \t\n]+" " "
                                      (scansion-bench--node-text n)))))
                          (when (and real (not (string-empty-p text)))
                            (push (cons text real) acc)))
                      (mapc #'walk (cddr n))))))
      (walk node))
    (nreverse acc)))

(defun scansion-bench--gold (real)
  "Convert a `real' attribute to a list of alternative readings.
Each reading is a list of 0/1.  `|' separates alternative scansions,
`(-)' marks an optional final unstressed syllable, `^' is annotation."
  (let (readings)
    (dolist (part (split-string real "|"))
      (setq part (replace-regexp-in-string "[ \t^]" "" part))
      ;; Optional syllables in parens: expand to with/without variants.
      (let ((variants (list ""))
            (i 0) (len (length part)))
        (while (< i len)
          (if (eq (aref part i) ?\()
              (let* ((close (or (cl-position ?\) part :start i) (1- len)))
                     (opt (substring part (1+ i) close)))
                (setq variants
                      (append (mapcar (lambda (v) (concat v opt)) variants)
                              variants)
                      i (1+ close)))
            (setq variants (mapcar (lambda (v)
                                     (concat v (string (aref part i))))
                                   variants)
                  i (1+ i))))
        (dolist (v variants)
          (when (string-match-p "\\`[-+]+\\'" v)
            (push (mapcar (lambda (c) (if (eq c ?+) 1 0)) (string-to-list v))
                  readings)))))
    (nreverse readings)))

(defun scansion-bench--diff (a b)
  "Number of positions where lists A and B disagree."
  (cl-loop for x in a for y in b count (not (eql x y))))

(defun scansion-bench--ours (text)
  "Run scansion.el on TEXT, return list of stress values (2 counts as 1)."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (mapcar (lambda (s) (pcase (cdr s) (2 1) (v v)))
            (scansion--line-syllables))))

(defun scansion-bench-run ()
  (scansion--load-cmudict)
  (let* ((dir (expand-file-name "bench/data/for_better_for_verse/poems"
                                scansion-bench--root))
         (files (cl-remove-if
                 (lambda (f) (string-match-p "Author - Title" f))
                 (directory-files dir t "\\.xml\\'")))
         (n-lines 0) (n-unparseable 0)
         (n-count-ok 0)
         (n-syl 0) (n-syl-ok 0) (n-syl-iamb 0)
         (n-exact 0)
         (count-errors nil) (stress-errors nil))
    (dolist (file files)
      (dolist (entry (scansion-bench--lines (scansion-bench--parse-file file)))
        (let* ((text (car entry))
               (gold (scansion-bench--gold (cdr entry))))
          (if (not gold)
              (cl-incf n-unparseable)
            (cl-incf n-lines)
            (let* ((ours (scansion-bench--ours text))
                   (candidates (cl-remove (length ours) gold
                                          :key #'length :test-not #'eql)))
              (if (null candidates)
                  (push (list (mapconcat
                               #'number-to-string
                               (cl-remove-duplicates (mapcar #'length gold))
                               "/")
                              (length ours) text (file-name-base file))
                        count-errors)
                (cl-incf n-count-ok)
                ;; Score against the best-matching alternative reading.
                (let* ((reading (car (cl-sort candidates #'<
                                              :key (lambda (r)
                                                     (scansion-bench--diff
                                                      r ours)))))
                       (wrong (scansion-bench--diff reading ours)))
                  (cl-loop for g in reading
                           for o in ours
                           for i from 0
                           do (cl-incf n-syl)
                              (when (eql g o) (cl-incf n-syl-ok))
                              (when (eql g (if (cl-oddp i) 1 0))
                                (cl-incf n-syl-iamb)))
                  (if (zerop wrong) (cl-incf n-exact)
                    (push (cons wrong (list text reading ours))
                          stress-errors)))))))))
    (princ (format "poems:                 %d\n" (length files)))
    (princ (format "lines with gold:       %d  (+%d unparseable real=)\n"
                   n-lines n-unparseable))
    (princ (format "syllable-count acc:    %.1f%%  (%d/%d lines)\n"
                   (* 100.0 (/ n-count-ok 1.0 n-lines)) n-count-ok n-lines))
    (princ (format "per-syllable stress:   %.1f%%  (%d/%d, count-matched lines)\n"
                   (* 100.0 (/ n-syl-ok 1.0 n-syl)) n-syl-ok n-syl))
    (princ (format "  always-iambic base:  %.1f%%\n"
                   (* 100.0 (/ n-syl-iamb 1.0 n-syl))))
    (princ (format "line exact match:      %.1f%%  (%d/%d)\n"
                   (* 100.0 (/ n-exact 1.0 n-count-ok)) n-exact n-count-ok))
    (princ "\nSample count mismatches (gold vs ours):\n")
    (setq count-errors (nreverse count-errors))
    (dolist (e (cl-subseq count-errors 0 (min 30 (length count-errors))))
      (princ (apply #'format "  %3s vs %2d  %-60s [%s]\n" e)))
    (princ "\nWorst stress mismatches on count-matched lines:\n")
    (setq stress-errors (cl-sort stress-errors #'> :key #'car))
    (dolist (e (cl-subseq stress-errors 0 (min 10 (length stress-errors))))
      (pcase-let ((`(,wrong ,text ,gold ,ours) (cons (car e) (cdr e))))
        (princ (format "  %d wrong: %s\n    gold %s\n    ours %s\n"
                       wrong text
                       (mapconcat #'number-to-string gold "")
                       (mapconcat #'number-to-string ours "")))))))

(scansion-bench-run)
;;; bench.el ends here
