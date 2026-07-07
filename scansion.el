;;; scansion.el --- Line-by-line scansion overlays for verse -*- lexical-binding: t; -*-

;; Author: Yaxel Perez <yaxel@alchemicalcomputing.com>
;; Version: 0.1
;; Package-Requires: ((emacs "27.1"))
;; Keywords: wp, poetry, prosody
;; URL: https://github.com/yaxel/emacs-prosody

;;; Commentary:

;; `scansion-mode' is a minor mode that displays the metrical scansion of
;; each line of verse as an overlay line above it:
;;
;;     ˘  /   ˘   /   ˘    /      ˘  /     ˘   /
;;    So long as men can breathe, or eyes can see,
;;
;; Stress data comes from the CMU Pronouncing Dictionary (cmudict.dict,
;; expected alongside this file).  Syllable *columns* are derived from
;; spelling (vowel groups with silent-e handling); stress *values* come
;; from cmudict, preferring the pronunciation variant whose syllable
;; count matches the spelling analysis.
;;
;; Because scansion is inherently ambiguous ("this" may be stressed or
;; unstressed depending on context), you can toggle any syllable's mark
;; with `scansion-toggle-at-point', or override a word globally with
;; `scansion-set-word'.
;;
;; `scansion-describe-line' guesses the meter of the current line
;; (e.g. "iambic pentameter").
;;
;; No keybindings are defined; bind the commands as you see fit.

;;; Code:

(require 'cl-lib)
(require 'seq)

(defgroup scansion nil
  "Display metrical scansion of verse."
  :group 'wp
  :prefix "scansion-")

;;;; Customization

(defcustom scansion-unstressed-mark ?˘
  "Character marking an unstressed syllable."
  :type 'character)

(defcustom scansion-stressed-mark ?/
  "Character marking a stressed syllable."
  :type 'character)

(defcustom scansion-secondary-mark ?\\
  "Character marking a syllable with secondary stress."
  :type 'character)

(defcustom scansion-unknown-mark ?x
  "Character marking a syllable of unknown stress."
  :type 'character)

(defcustom scansion-cmudict-file
  (expand-file-name "cmudict.dict"
                    (file-name-directory (or load-file-name
                                             buffer-file-name
                                             default-directory)))
  "Path to the CMU pronouncing dictionary file."
  :type 'file)

(defcustom scansion-guess-unknown t
  "If non-nil, guess stress for words missing from the dictionary.
Monosyllables are guessed stressed; polysyllables alternate starting
stressed.  If nil, unknown words are marked with `scansion-unknown-mark'."
  :type 'boolean)

(defcustom scansion-idle-delay 0.3
  "Seconds of idle time before refreshing scansion after an edit."
  :type 'number)

(defcustom scansion-stress-overrides nil
  "Alist of (WORD . PATTERN) global stress overrides.
WORD is a lowercase string.  PATTERN is a string of digits, one per
syllable: 0 = unstressed, 1 = stressed, 2 = secondary stress.
For example: ((\"desert\" . \"01\"))."
  :type '(alist :key-type string :value-type string))

(defcustom scansion-function-words
  '("a" "an" "the" "and" "but" "or" "nor" "so" "yet" "as" "at" "by"
    "for" "from" "in" "of" "off" "on" "to" "up" "with" "am" "are" "is"
    "was" "were" "be" "been" "can" "could" "shall" "should" "will"
    "would" "may" "might" "must" "do" "does" "did" "has" "have" "had"
    "it" "its" "his" "her" "him" "my" "your" "their" "our" "us" "them"
    "that" "this" "these" "those" "if" "than" "then" "when" "while"
    "there" "here" "not" "o" "oh" "'tis" "'twas" "th'" "ye"
    "thou" "thy" "thee")
  "Monosyllabic words treated as unstressed by default.
The CMU dictionary gives citation-form stress, which marks most
function words stressed; in verse they are usually weak positions.
Toggle individual instances with `scansion-toggle-at-point'."
  :type '(repeat string))

;;;; Faces

(defface scansion-stressed
  '((t :inherit font-lock-keyword-face :weight bold))
  "Face for stressed syllable marks.")

(defface scansion-unstressed
  '((t :inherit font-lock-comment-face))
  "Face for unstressed syllable marks.")

(defface scansion-unknown
  '((t :inherit warning))
  "Face for unknown syllable marks.")

;;;; CMU dictionary

(defvar scansion--cmudict nil
  "Hash table mapping words to lists of stress patterns.
Each value is a list of variants; each variant is a list of stress
numbers (0, 1, or 2), one per syllable, in pronunciation order.")

(defun scansion--load-cmudict ()
  "Load the CMU dictionary into `scansion--cmudict' if not yet loaded."
  (unless scansion--cmudict
    (unless (file-readable-p scansion-cmudict-file)
      (user-error "Cannot read cmudict at %s (see `scansion-cmudict-file')"
                  scansion-cmudict-file))
    (message "scansion: loading CMU dictionary...")
    (let ((dict (make-hash-table :test 'equal :size 140000)))
      (with-temp-buffer
        (insert-file-contents scansion-cmudict-file)
        (while (not (eobp))
          (when (looking-at
                 "\\([a-z][a-z'._-]*\\)\\(?:([0-9]+)\\)? \\([^#\n]+\\)")
            (let ((word (match-string 1))
                  (phones (match-string 2))
                  (stresses nil)
                  (start 0))
              (while (string-match "[012]" phones start)
                (push (- (aref phones (match-beginning 0)) ?0) stresses)
                (setq start (match-end 0)))
              (when stresses
                (puthash word
                         (nconc (gethash word dict) (list (nreverse stresses)))
                         dict))))
          (forward-line 1)))
      (setq scansion--cmudict dict))
    (message "scansion: loaded %d words" (hash-table-count scansion--cmudict))))

;;;; Syllabification (columns from spelling)

(defconst scansion--vowels '(?a ?e ?i ?o ?u ?y))

(defun scansion--vowel-p (ch)
  (memq ch scansion--vowels))

(defun scansion--vowel-groups (word)
  "Return list of start indices of vowel groups in lowercase WORD.
Word-initial y is treated as a consonant."
  (let ((i 0) (len (length word)) (groups nil) (in-vowel nil))
    (while (< i len)
      (let* ((ch (aref word i))
             (v (and (scansion--vowel-p ch)
                     (not (and (eq ch ?y) (= i 0))))))
        (if v
            (unless in-vowel
              (push i groups)
              (setq in-vowel t))
          (setq in-vowel nil)))
      (setq i (1+ i)))
    (nreverse groups)))

(defun scansion--syllable-positions (word)
  "Return indices of syllable nuclei in WORD, per spelling heuristics.
Handles silent final -e, -ed, and -es, and the consonant+le rule."
  (let* ((word (downcase word))
         (groups (scansion--vowel-groups word))
         (len (length word)))
    (when (and (> (length groups) 1) (> len 2))
      (let* ((last (car (last groups)))
             (prev (aref word (1- last))))
        (cond
         ;; Final lone "-e": silent (care) unless consonant+le (table).
         ((and (= last (1- len)) (eq (aref word last) ?e))
          (unless (and (eq prev ?l)
                       (>= last 2)
                       (not (scansion--vowel-p (aref word (- last 2)))))
            (setq groups (butlast groups))))
         ;; Final "-ed": silent (walked) unless after t/d (wanted).
         ((and (= last (- len 2))
               (eq (aref word last) ?e)
               (eq (aref word (1- len)) ?d))
          (unless (memq prev '(?t ?d))
            (setq groups (butlast groups))))
         ;; Final "-es": silent (makes) unless after a sibilant (boxes).
         ((and (= last (- len 2))
               (eq (aref word last) ?e)
               (eq (aref word (1- len)) ?s))
          (unless (or (memq prev '(?s ?x ?z ?c ?g ?j))
                      (and (eq prev ?h)
                           (>= last 2)
                           (memq (aref word (- last 2)) '(?c ?s))))
            (setq groups (butlast groups)))))))
    groups))

;;;; Stress assignment

(defun scansion--pattern-to-list (pattern)
  "Convert a digit string PATTERN like \"010\" to a list (0 1 0)."
  (mapcar (lambda (c) (- c ?0)) (string-to-list pattern)))

(defun scansion--fit (pattern n)
  "Fit stress list PATTERN to exactly N syllables."
  (let ((len (length pattern)))
    (cond ((= len n) pattern)
          ((> len n) (seq-take pattern n))
          (t (append pattern (make-list (- n len) 0))))))

(defun scansion--word-stress (word n)
  "Return a list of N stress values for WORD.
Values are 0 (unstressed), 1 (stressed), 2 (secondary), or nil (unknown)."
  (let* ((w (downcase word))
         (override (cdr (assoc w scansion-stress-overrides)))
         (variants (and scansion--cmudict (gethash w scansion--cmudict))))
    (cond
     (override
      (scansion--fit (scansion--pattern-to-list override) n))
     ;; Monosyllabic function words: weak by default.
     ((and (= n 1) (member w scansion-function-words))
      '(0))
     ;; cmudict: prefer the variant with a matching syllable count.
     (variants
      (scansion--fit (or (cl-find n variants :key #'length) (car variants)) n))
     ;; Unknown word.
     ((= n 1) '(1))
     (scansion-guess-unknown
      (cl-loop for i below n collect (if (cl-evenp i) 1 0)))
     (t (make-list n nil)))))

(defun scansion--mark (stress)
  "Return (CHAR . FACE) for STRESS value."
  (pcase stress
    (0 (cons scansion-unstressed-mark 'scansion-unstressed))
    (1 (cons scansion-stressed-mark 'scansion-stressed))
    (2 (cons scansion-secondary-mark 'scansion-stressed))
    (_ (cons scansion-unknown-mark 'scansion-unknown))))

;;;; Per-syllable overrides (buffer-local, marker-based)

(defvar-local scansion--syllable-overrides nil
  "Alist of (MARKER . STRESS) local overrides for individual syllables.")

(defun scansion--local-override (pos)
  "Return the local stress override at buffer position POS, or nil."
  (cdr (cl-find-if (lambda (cell)
                     (eq (marker-position (car cell)) pos))
                   scansion--syllable-overrides)))

(defun scansion--set-local-override (pos stress)
  "Set (or clear, if STRESS is nil) the syllable override at POS."
  (setq scansion--syllable-overrides
        (cl-delete-if (lambda (cell)
                        (let ((p (marker-position (car cell))))
                          (when (or (null p) (eq p pos))
                            (set-marker (car cell) nil)
                            t)))
                      scansion--syllable-overrides))
  (when stress
    (push (cons (copy-marker pos) stress) scansion--syllable-overrides)))

;;;; Line analysis and rendering

(defconst scansion--word-regexp "[A-Za-z][A-Za-z']*")

(defun scansion--line-syllables ()
  "Analyze the current line.
Return a list of (BUFFER-POS . STRESS) for each syllable nucleus,
with local overrides applied."
  (let ((eol (line-end-position))
        (result nil))
    (save-excursion
      (goto-char (line-beginning-position))
      (while (re-search-forward scansion--word-regexp eol t)
        (let* ((start (match-beginning 0))
               (word (match-string-no-properties 0))
               (positions (scansion--syllable-positions word))
               (stresses (scansion--word-stress word (length positions))))
          (cl-loop for offset in positions
                   for stress in stresses
                   for pos = (+ start offset)
                   do (push (cons pos (or (scansion--local-override pos)
                                          stress))
                            result)))))
    (nreverse result)))

(defun scansion--line-mark-string ()
  "Return the propertized mark string for the current line, or nil."
  (let ((syllables (scansion--line-syllables))
        (bol (line-beginning-position)))
    (when syllables
      (let ((marks (make-string (1+ (- (caar (last syllables)) bol)) ?\s)))
        (pcase-dolist (`(,pos . ,stress) syllables)
          (let ((col (- pos bol))
                (mark (scansion--mark stress)))
            (aset marks col (car mark))
            (put-text-property col (1+ col) 'face (cdr mark) marks)))
        marks))))

(defvar scansion-mode)

(defun scansion--remove-overlays (&optional start end)
  (remove-overlays (or start (point-min)) (or end (point-max)) 'scansion t))

(defun scansion--refresh (&optional buffer)
  "Rebuild all scansion overlays in BUFFER (default: current buffer)."
  (with-current-buffer (or buffer (current-buffer))
    (when scansion-mode
      (scansion--load-cmudict)
      (with-silent-modifications
        (scansion--remove-overlays)
        (save-excursion
          (goto-char (point-min))
          (while (not (eobp))
            (let ((marks (scansion--line-mark-string)))
              (when marks
                (let* ((bol (line-beginning-position))
                       (ov (make-overlay bol bol)))
                  (overlay-put ov 'scansion t)
                  (overlay-put ov 'before-string
                               (concat marks (propertize "\n" 'cursor t))))))
            (forward-line 1)))))))

;;;; Idle refresh

(defvar-local scansion--timer nil)

(defun scansion--schedule-refresh (&rest _)
  (when scansion--timer
    (cancel-timer scansion--timer))
  (setq scansion--timer
        (run-with-idle-timer scansion-idle-delay nil
                             #'scansion--refresh (current-buffer))))

;;;; Commands

(defun scansion-refresh ()
  "Recompute scansion overlays for the whole buffer."
  (interactive)
  (scansion--refresh))

(defun scansion--syllable-at-point ()
  "Return the buffer position of the syllable nucleus nearest point."
  (let* ((syllables (scansion--line-syllables))
         (pt (point)))
    (unless syllables
      (user-error "No syllables on this line"))
    (caar (sort (copy-sequence syllables)
                (lambda (a b)
                  (< (abs (- (car a) pt)) (abs (- (car b) pt))))))))

(defun scansion-toggle-at-point (&optional clear)
  "Toggle the stress mark of the syllable at point.
With prefix argument CLEAR, remove the local override instead."
  (interactive "P")
  (let* ((pos (scansion--syllable-at-point))
         (current (cdr (assoc pos (scansion--line-syllables)))))
    (scansion--set-local-override
     pos (unless clear (if (eq current 1) 0 1)))
    (scansion--refresh)))

(defun scansion-set-word (word pattern)
  "Globally override the stress PATTERN of WORD.
PATTERN is a digit string, one digit per syllable:
0 = unstressed, 1 = stressed, 2 = secondary.  An empty pattern
removes the override.  Use `customize-save-variable' on
`scansion-stress-overrides' to persist across sessions."
  (interactive
   (let* ((w (downcase (or (thing-at-point 'word t)
                           (read-string "Word: "))))
          (n (length (scansion--syllable-positions w))))
     (list w (read-string
              (format "Stress pattern for %s (%d syllable%s, e.g. %s): "
                      w n (if (= n 1) "" "s")
                      (mapconcat #'number-to-string
                                 (scansion--word-stress w n) ""))))))
  (setq word (downcase word))
  (setq scansion-stress-overrides
        (assoc-delete-all word scansion-stress-overrides))
  (unless (string-empty-p pattern)
    (unless (string-match-p "\\`[012]+\\'" pattern)
      (user-error "Pattern must contain only 0, 1, or 2"))
    (push (cons word pattern) scansion-stress-overrides))
  (scansion--refresh))

(defconst scansion--feet
  '(((1 0)   . "trochaic")
    ((0 1)   . "iambic")
    ((0 0 1) . "anapestic")
    ((1 0 0) . "dactylic"))
  "Foot patterns and their adjective names.")

(defconst scansion--meter-names
  ["monometer" "dimeter" "trimeter" "tetrameter"
   "pentameter" "hexameter" "heptameter" "octameter"])

(defun scansion-describe-line ()
  "Describe the syllable count and likely meter of the current line."
  (interactive)
  (let* ((stresses (mapcar (lambda (s)
                             ;; Secondary counts as stressed; unknown wild.
                             (pcase (cdr s) (2 1) (v v)))
                           (scansion--line-syllables)))
         (n (length stresses)))
    (if (zerop n)
        (message "No syllables on this line")
      (let ((best nil) (best-misses n))
        (pcase-dolist (`(,foot . ,name) scansion--feet)
          (when (zerop (mod n (length foot)))
            (let ((misses (cl-loop for s in stresses
                                   for i from 0
                                   for expected = (nth (mod i (length foot))
                                                       foot)
                                   count (and s (/= s expected))))
                  (feet (/ n (length foot))))
              (when (and (< misses best-misses)
                         (<= feet (length scansion--meter-names)))
                (setq best (format "%s %s" name
                                   (aref scansion--meter-names (1- feet)))
                      best-misses misses)))))
        (message "%d syllables%s" n
                 (cond ((null best) "")
                       ((zerop best-misses) (format " — %s" best))
                       (t (format " — %s (%d substitution%s)"
                                  best best-misses
                                  (if (= best-misses 1) "" "s")))))))))

;;;; Minor mode

;;;###autoload
(define-minor-mode scansion-mode
  "Display metrical scansion above each line of verse."
  :lighter " ˘/"
  (if scansion-mode
      (progn
        (add-hook 'after-change-functions #'scansion--schedule-refresh nil t)
        (scansion--refresh))
    (remove-hook 'after-change-functions #'scansion--schedule-refresh t)
    (when scansion--timer
      (cancel-timer scansion--timer)
      (setq scansion--timer nil))
    (dolist (cell scansion--syllable-overrides)
      (set-marker (car cell) nil))
    (setq scansion--syllable-overrides nil)
    (scansion--remove-overlays)))

(provide 'scansion)
;;; scansion.el ends here
