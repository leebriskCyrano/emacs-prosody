;;; scansion.el --- Line-by-line scansion overlays for verse -*- lexical-binding: t; -*-

;; Author: Yaxel Perez <yaxel@alchemicalcomputing.com>
;; Version: 0.2
;; Package-Requires: ((emacs "27.1"))
;; Keywords: wp, poetry, prosody
;; URL: https://github.com/yaxel/emacs-scansion

;;; Commentary:

;; `scansion-mode' is a minor mode that displays the metrical scansion of
;; each line of verse as an overlay line above it:
;;
;;     ˘  /   ˘   /   ˘    /      ˘  /     ˘   /
;;    So long as men can breathe, or eyes can see,
;;
;; Stress data comes from the CMU Pronouncing Dictionary (cmudict.dict,
;; expected alongside this file).  Syllable *columns* are derived from
;; spelling (vowel groups with silent-e handling); syllable *counts* and
;; stress *values* come from cmudict: when spelling and dictionary
;; disagree on the number of syllables, the dictionary wins and the
;; spelling analysis is stretched (hiatus splitting: "qui-et") or
;; shrunk (silent letters: "stately") to fit.
;;
;; Because scansion is inherently ambiguous ("this" may be stressed or
;; unstressed depending on context), you can adjust the analysis:
;;   `scansion-toggle-at-point'        flip a syllable between ˘ and /
;;   `scansion-elide-at-point'         remove a syllable (o'er, heav'n)
;;   `scansion-add-syllable-at-point'  add one (belovèd, wingèd)
;;   `scansion-set-word'               override a word globally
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
  "Seconds of idle time before rescanning the word being typed.
Edited lines refresh immediately, but the word at point is skipped
while you are typing it and rescanned after this pause.  Bulk changes
larger than `scansion-live-line-limit' also wait for this delay."
  :type 'number)

(defcustom scansion-live-line-limit 200
  "Maximum number of changed lines to re-scan immediately per command.
Larger changes (bulk pastes, reverts) are refreshed after
`scansion-idle-delay' of idle time instead."
  :type 'integer)

(defcustom scansion-allowed-modes '(text-mode)
  "Major modes (including derivatives) where `scansion-mode' may enable.
The default, `text-mode', covers plain text, Markdown, and Org.
Set to nil to allow scansion in any buffer."
  :type '(repeat symbol))

(defvar scansion-skip-line-functions nil
  "Abnormal hook deciding whether to skip the current line.
Each function is called with point at the beginning of the line, with
no arguments; if any returns non-nil, the line gets no scansion marks.
Use `add-hook' with LOCAL to install mode-specific predicates.
Markdown buffers get `scansion-markdown-skip-p' automatically.")

(defcustom scansion-stress-overrides nil
  "Alist of (WORD . PATTERN) global stress overrides.
WORD is a lowercase string (apostrophes trimmed at the edges).
PATTERN is a string of digits, one per syllable: 0 = unstressed,
1 = stressed, 2 = secondary stress.  The pattern's length also
overrides the syllable count.  For example: ((\"desert\" . \"01\"))."
  :type '(alist :key-type string :value-type string))

(defcustom scansion-function-words
  '("a" "an" "the" "and" "but" "or" "nor" "so" "yet" "as" "at" "by"
    "for" "from" "in" "of" "off" "on" "to" "up" "with" "am" "are" "is"
    "was" "were" "be" "been" "can" "could" "shall" "should" "will"
    "would" "may" "might" "must" "do" "does" "did" "has" "have" "had"
    "it" "its" "his" "her" "him" "my" "your" "their" "our" "us" "them"
    "that" "this" "these" "those" "if" "than" "then" "when" "while"
    "there" "here" "not" "o" "oh" "tis" "twas" "th" "ye"
    "thou" "thy" "thee")
  "Monosyllabic words treated as unstressed by default.
Compared against words normalized to lowercase with edge apostrophes
trimmed (so \"'Tis\" matches \"tis\").  The CMU dictionary gives
citation-form stress, which marks most function words stressed; in
verse they are usually weak positions.  Toggle individual instances
with `scansion-toggle-at-point'."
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

;;;; Word normalization

(defconst scansion--accent-map
  '((?à . ?a) (?á . ?a) (?â . ?a) (?ä . ?a) (?ā . ?a)
    (?è . ?e) (?é . ?e) (?ê . ?e) (?ë . ?e) (?ē . ?e)
    (?ì . ?i) (?í . ?i) (?î . ?i) (?ï . ?i) (?ī . ?i)
    (?ò . ?o) (?ó . ?o) (?ô . ?o) (?ö . ?o) (?ō . ?o)
    (?ù . ?u) (?ú . ?u) (?û . ?u) (?ü . ?u) (?ū . ?u)
    (?’ . ?'))
  "Length-preserving character folds applied before analysis.")

(defun scansion--normalize (word)
  "Downcase WORD, folding accents and curly apostrophes.
The result has the same length as WORD, so letter indices carry over."
  (let ((s (downcase word)))
    (dotimes (i (length s))
      (let ((fold (assq (aref s i) scansion--accent-map)))
        (when fold (aset s i (cdr fold)))))
    s))

(defun scansion--lookup-key (norm)
  "Dictionary key for normalized word NORM: trim edge apostrophes."
  (replace-regexp-in-string "\\`'+\\|'+\\'" "" norm))

;;;; CMU dictionary

(defvar scansion--cmudict nil
  "Hash table mapping words to lists of stress patterns.
Each value is a list of variants; each variant is a list of stress
numbers (0, 1, or 2), one per syllable, in pronunciation order.")

(defconst scansion--contractions
  '(("o'er" (1)) ("e'er" (1)) ("ne'er" (1)) ("e'en" (1))
    ("howe'er" (0 1)) ("whate'er" (0 1)) ("whene'er" (0 1))
    ("where'er" (0 1)) ("soe'er" (0 1)))
  "Poetic contractions absent from cmudict: (WORD VARIANT...).")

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
      (pcase-dolist (`(,word . ,variants) scansion--contractions)
        (puthash word variants dict))
      (setq scansion--cmudict dict))
    (message "scansion: loaded %d words" (hash-table-count scansion--cmudict))))

;;;; Syllabification (columns from spelling)

(defconst scansion--vowels '(?a ?e ?i ?o ?u ?y))

(defun scansion--vowel-p (ch)
  (memq ch scansion--vowels))

(defun scansion--vowel-groups (word)
  "Return vowel groups of normalized WORD, as lists of letter indices.
Word-initial y and u-after-q are treated as consonants."
  (let ((i 0) (len (length word)) (groups nil) (current nil))
    (while (< i len)
      (let* ((ch (aref word i))
             (v (and (scansion--vowel-p ch)
                     (not (and (eq ch ?y) (= i 0)))
                     (not (and (eq ch ?u) (> i 0)
                               (eq (aref word (1- i)) ?q))))))
        (if v
            (push i current)
          (when current
            (push (nreverse current) groups)
            (setq current nil))))
      (setq i (1+ i)))
    (when current (push (nreverse current) groups))
    (nreverse groups)))

(defun scansion--silent-adjust (word groups)
  "Apply silent -e/-ed/-es spelling rules to GROUPS of WORD.
Return (GROUPS . DROPPED) where DROPPED is the removed group, if any."
  (let ((len (length word))
        (dropped nil))
    (when (and (> (length groups) 1) (> len 2))
      (let* ((last-group (car (last groups)))
             (start (car last-group))
             (prev (aref word (1- start)))
             (lone-e (and (null (cdr last-group))
                          (eq (aref word start) ?e))))
        (cl-flet ((c+le-p ()
                    ;; Consonant+le keeps its syllable (ta-ble), but a
                    ;; doubled l does not (Middle English "smalle").
                    (and (eq prev ?l)
                         (>= start 2)
                         (let ((before (aref word (- start 2))))
                           (and (not (scansion--vowel-p before))
                                (not (eq before ?l)))))))
          (cond
           ;; Final lone "-e": silent (care) unless consonant+le (table).
           ((and lone-e (= start (1- len)))
            (unless (c+le-p)
              (setq groups (butlast groups) dropped last-group)))
           ;; Final "-ed": silent (walked) unless after t/d (wanted)
           ;; or consonant+l (startled, burbled).
           ((and lone-e (= start (- len 2)) (eq (aref word (1- len)) ?d))
            (unless (or (memq prev '(?t ?d)) (c+le-p))
              (setq groups (butlast groups) dropped last-group)))
           ;; Final "-es": silent (makes) unless after a sibilant (boxes).
           ((and lone-e (= start (- len 2)) (eq (aref word (1- len)) ?s))
            (unless (or (memq prev '(?s ?x ?z ?c ?g ?j))
                        (and (eq prev ?h)
                             (>= start 2)
                             (memq (aref word (- start 2)) '(?c ?s))))
              (setq groups (butlast groups) dropped last-group)))))))
    (cons groups dropped)))

(defun scansion--hiatus-split (word groups)
  "Split i/y+vowel hiatus in GROUPS of WORD (Ju-li-a, pro-phe-sy-ing).
Used for words missing from the dictionary, where proper nouns
(Lesbia, Ophelia) and nonce words (frumious) are common.  The pairs
ia/io/iu and yi split; ie is a digraph (priest, busie) and does not."
  (cl-loop for g in groups
           for a = (aref word (car g))
           for b = (and (cdr g) (aref word (cadr g)))
           if (or (and (memq a '(?i ?y)) (memq b '(?a ?o ?u)))
                  (and (eq a ?y) (eq b ?i)))
           append (list (list (car g)) (cdr g))
           else collect g))

(defun scansion--reconcile (word groups dropped target)
  "Stretch or shrink GROUPS of WORD toward TARGET syllables.
Expanding restores DROPPED (a silent group) and then splits
multi-letter groups (hiatus: qui-et, po-em).  Shrinking removes lone
`e' groups first (state-ly), then trailing groups.  Returns the
adjusted group list; the result may still fall short of TARGET if
there are not enough vowel letters."
  (let ((n (length groups)))
    ;; Expand.
    (when (and dropped (< n target))
      (setq groups (append groups (list dropped))
            n (1+ n)))
    (while (and (< n target) (cl-find-if #'cdr groups))
      (let ((widest (cl-reduce (lambda (a b)
                                 (if (>= (length a) (length b)) a b))
                               groups)))
        (setq groups (cl-loop for g in groups
                              if (eq g widest)
                              append (list (list (car g)) (cdr g))
                              else collect g)
              n (1+ n))))
    ;; Shrink.
    (while (> n target)
      (let ((victim (cl-find-if (lambda (g)
                                  (and (null (cdr g))
                                       (eq (aref word (car g)) ?e)))
                                (cdr (reverse groups)))))
        (setq groups (if victim
                         (cl-remove victim groups :test #'eq)
                       (butlast groups))
              n (1- n))))
    groups))

;;;; Per-word analysis

(defun scansion--pattern-to-list (pattern)
  "Convert a digit string PATTERN like \"010\" to a list (0 1 0)."
  (mapcar (lambda (c) (- c ?0)) (string-to-list pattern)))

(defun scansion--fit (pattern n)
  "Fit stress list PATTERN to exactly N syllables."
  (let ((len (length pattern)))
    (cond ((= len n) pattern)
          ((> len n) (seq-take pattern n))
          (t (append pattern (make-list (- n len) 0))))))

(defun scansion--choose-variant (variants estimate)
  "Pick from VARIANTS the stress list closest in length to ESTIMATE."
  (let ((best nil) (best-d most-positive-fixnum))
    (dolist (v variants)
      (let ((d (abs (- (length v) estimate))))
        (when (< d best-d)
          (setq best v best-d d))))
    best))

(defun scansion--word-syllables (word)
  "Analyze WORD as it appears in the buffer.
Return (POSITIONS . STRESSES): letter indices of syllable nuclei and
stress values (0, 1, 2, or nil for unknown), reconciled with the
dictionary's syllable count."
  (let* ((norm (scansion--normalize word))
         (key (scansion--lookup-key norm))
         (adjusted (scansion--silent-adjust norm (scansion--vowel-groups norm)))
         (groups (car adjusted))
         (dropped (cdr adjusted))
         (accented (cl-loop for i below (length word)
                            thereis (/= (downcase (aref word i))
                                        (aref norm i)))))
    ;; An explicit accent (belovèd, wingèd) marks a sounded vowel: undo
    ;; a silent-letter drop of an accented letter.
    (when (and dropped
               (/= (downcase (aref word (car dropped)))
                   (aref norm (car dropped))))
      (setq groups (append groups (list dropped))
            dropped nil))
    (let ((estimate (length groups)))
    (when (or groups dropped)
      (let* ((override (cdr (assoc key scansion-stress-overrides)))
             (variants (cond
                        (override (list (scansion--pattern-to-list override)))
                        (scansion--cmudict (gethash key scansion--cmudict))))
             (variant (and variants
                           (scansion--choose-variant variants estimate)))
             (groups (if variants groups
                       (scansion--hiatus-split norm groups)))
             (estimate (length groups))
             ;; Accented words never shrink below their spelling count.
             (target (cond ((null variant) estimate)
                           (accented (max (length variant) estimate))
                           (t (length variant))))
             (groups (scansion--reconcile norm groups dropped target))
             (n (length groups))
             (stresses
              (cond
               ((and (= n 1) (not override)
                     (member key scansion-function-words))
                '(0))
               (variant (scansion--fit variant n))
               ((= n 1) '(1))
               (scansion-guess-unknown
                (cl-loop for i below n collect (if (cl-evenp i) 1 0)))
               (t (make-list n nil)))))
        (cons (mapcar #'car groups) stresses))))))

;;;; Per-syllable overrides (buffer-local, marker-based)

(defvar-local scansion--syllable-overrides nil
  "Alist of (MARKER . VALUE) local per-syllable overrides.
VALUE is a stress number (0, 1, 2) or the symbol `elide'.  A stress
value on a computed nucleus replaces its stress; on a vowel letter
that is not a nucleus it *adds* a syllable there; `elide' removes
the nucleus at that position.")

(defun scansion--line-overrides (bol eol)
  "Return (POS . VALUE) overrides within BOL..EOL, dropping dead markers."
  (let (result)
    (setq scansion--syllable-overrides
          (cl-delete-if (lambda (cell)
                          (null (marker-position (car cell))))
                        scansion--syllable-overrides))
    (pcase-dolist (`(,marker . ,value) scansion--syllable-overrides)
      (let ((pos (marker-position marker)))
        (when (and (>= pos bol) (< pos eol))
          (push (cons pos value) result))))
    result))

(defun scansion--set-local-override (pos value)
  "Set (or clear, if VALUE is nil) the syllable override at POS."
  (setq scansion--syllable-overrides
        (cl-delete-if (lambda (cell)
                        (let ((p (marker-position (car cell))))
                          (when (or (null p) (eq p pos))
                            (set-marker (car cell) nil)
                            t)))
                      scansion--syllable-overrides))
  (when value
    (push (cons (copy-marker pos) value) scansion--syllable-overrides)))

;;;; Mode-specific line skipping

(defun scansion--markdown-front-matter-p ()
  "Non-nil if point is inside YAML front matter at buffer start."
  (save-excursion
    (let ((pos (point))
          (limit (save-excursion
                   (goto-char (point-min))
                   (forward-line 200)
                   (point))))
      (goto-char (point-min))
      (when (looking-at-p "---[ \t]*$")
        (forward-line 1)
        (let ((end (and (re-search-forward
                         "^\\(?:---\\|\\.\\.\\.\\)[ \t]*$" limit t)
                        (line-end-position))))
          (and end (<= pos end)))))))

(defun scansion--markdown-in-fence-p ()
  "Non-nil if point is inside a ``` or ~~~ fenced code block.
Fallback used when `markdown-mode' functions are unavailable."
  (save-excursion
    (let ((count 0))
      (while (re-search-backward "^[ \t]*\\(?:```\\|~~~\\)" nil t)
        (setq count (1+ count)))
      (cl-oddp count))))

(defun scansion-markdown-skip-p ()
  "Skip Markdown headings, YAML front matter, and code blocks.
Called with point at the beginning of the line."
  (or (looking-at-p "[ \t]*#+[ \t]")                 ; ATX heading
      (looking-at-p "[ \t]*\\(?:```\\|~~~\\)")       ; fence delimiter
      ;; Setext heading: text underlined by === or --- on the next line.
      (save-excursion
        (and (not (looking-at-p "[ \t]*$"))
             (zerop (forward-line 1))
             (looking-at-p "[ \t]*\\(?:=+\\|-+\\)[ \t]*$")))
      (scansion--markdown-front-matter-p)
      (if (fboundp 'markdown-code-block-at-point-p)
          (markdown-code-block-at-point-p)
        (scansion--markdown-in-fence-p))))

;;;; Line analysis

(defconst scansion--word-regexp "['’]?[[:alpha:]][[:alpha:]'’]*")

(defvar scansion--exclude nil
  "When non-nil, a (BEG . END) region whose words are not scanned.
Dynamically bound during live refresh to the word being typed.")

(defun scansion--line-syllables ()
  "Analyze the current line.
Return a sorted list of (BUFFER-POS . STRESS) for each syllable
nucleus, with local overrides (stress changes, elisions, added
syllables) applied."
  (let* ((bol (line-beginning-position))
         (eol (line-end-position))
         (overrides (scansion--line-overrides bol eol))
         (result nil))
    (when (save-excursion
            (goto-char bol)
            (run-hook-with-args-until-success 'scansion-skip-line-functions))
      (setq eol bol))                   ; skip: scan nothing, no marks
    (save-excursion
      (goto-char bol)
      (while (re-search-forward scansion--word-regexp eol t)
        (pcase (and (not (and scansion--exclude
                              (< (match-beginning 0) (cdr scansion--exclude))
                              (> (match-end 0) (car scansion--exclude))))
                    (scansion--word-syllables (match-string-no-properties 0)))
          (`(,positions . ,stresses)
           (cl-loop for offset in positions
                    for stress in stresses
                    do (push (cons (+ (match-beginning 0) offset) stress)
                             result))))))
    ;; Apply overrides: replace stress, elide, or add syllables.
    (pcase-dolist (`(,pos . ,value) overrides)
      (let ((cell (assq pos result)))
        (cond
         ((eq value 'elide)
          (when cell (setq result (delq cell result))))
         (cell (setcdr cell value))
         ((scansion--vowel-p (aref (scansion--normalize
                                    (char-to-string (char-after pos)))
                                   0))
          (push (cons pos value) result)))))
    (sort result #'car-less-than-car)))

;;;; Rendering

(defun scansion--line-mark-string ()
  "Return the propertized mark string for the current line, or nil.
Columns are display columns, so tabs and wide characters align."
  (let ((syllables (scansion--line-syllables)))
    (when syllables
      (let (cells)
        (save-excursion
          (pcase-dolist (`(,pos . ,stress) syllables)
            (goto-char pos)
            (push (cons (current-column) stress) cells)))
        (let ((marks (make-string (1+ (caar cells)) ?\s)))
          (pcase-dolist (`(,col . ,stress) cells)
            (pcase-let ((`(,char . ,face)
                         (pcase stress
                           (0 (cons scansion-unstressed-mark
                                    'scansion-unstressed))
                           (1 (cons scansion-stressed-mark
                                    'scansion-stressed))
                           (2 (cons scansion-secondary-mark
                                    'scansion-stressed))
                           (_ (cons scansion-unknown-mark
                                    'scansion-unknown)))))
              (aset marks col char)
              (put-text-property col (1+ col) 'face face marks)))
          marks)))))

(defvar scansion-mode)

(defun scansion--remove-overlays (start end)
  (remove-overlays start end 'scansion t))

(defun scansion--refresh-region (beg end)
  "Rebuild scansion overlays for the lines touching BEG..END."
  (scansion--load-cmudict)
  (with-silent-modifications
    (save-excursion
      (goto-char beg)
      (setq beg (line-beginning-position))
      (goto-char end)
      (setq end (line-end-position))
      (scansion--remove-overlays beg end)
      (goto-char beg)
      (while (and (<= (point) end) (not (eobp)))
        (let ((marks (scansion--line-mark-string)))
          (when marks
            (let* ((bol (line-beginning-position))
                   (ov (make-overlay bol (min (1+ bol) (line-end-position)))))
              (overlay-put ov 'scansion t)
              (overlay-put ov 'before-string
                           (concat marks (propertize "\n" 'cursor t))))))
        (forward-line 1)))))

;;;; Change tracking: live refresh with idle fallback

(defvar-local scansion--timer nil)
(defvar-local scansion--pending nil
  "Markers (BEG . END) bounding unrefreshed changes, or nil.")

(defun scansion--take-pending ()
  "Return (BEG . END) of the pending region and clear it, or nil."
  (when scansion--pending
    (prog1 (cons (marker-position (car scansion--pending))
                 (marker-position (cdr scansion--pending)))
      (set-marker (car scansion--pending) nil)
      (set-marker (cdr scansion--pending) nil)
      (setq scansion--pending nil))))

(defun scansion--schedule-idle ()
  (when scansion--timer
    (cancel-timer scansion--timer))
  (setq scansion--timer
        (run-with-idle-timer scansion-idle-delay nil
                             #'scansion--flush (current-buffer))))

(defun scansion--after-change (beg end _len)
  (when scansion-mode
    (if scansion--pending
        (progn
          (set-marker (car scansion--pending)
                      (min beg (marker-position (car scansion--pending))))
          (set-marker (cdr scansion--pending)
                      (max end (marker-position (cdr scansion--pending)))))
      (setq scansion--pending (cons (copy-marker beg) (copy-marker end t))))
    ;; Fallback for changes outside the command loop (processes, timers).
    (scansion--schedule-idle)))

(defun scansion--typed-word-bounds ()
  "Bounds of the word point is inside or just after, else nil."
  (let ((pt (point)))
    (save-excursion
      (skip-chars-backward "[:alpha:]'’")
      (and (< (point) pt)
           (looking-at scansion--word-regexp)
           (>= (match-end 0) pt)
           (cons (match-beginning 0) (match-end 0))))))

(defun scansion--post-command ()
  "Refresh changed lines immediately, skipping the word being typed."
  (when (and scansion-mode scansion--pending)
    (let ((beg (marker-position (car scansion--pending)))
          (end (marker-position (cdr scansion--pending))))
      (when (<= (count-lines beg (max beg end)) scansion-live-line-limit)
        (scansion--take-pending)
        (let ((scansion--exclude (scansion--typed-word-bounds)))
          (scansion--refresh-region beg end)
          (if (not scansion--exclude)
              (when scansion--timer
                (cancel-timer scansion--timer)
                (setq scansion--timer nil))
            ;; One more pass for the excluded word, after a pause.
            (scansion--after-change (car scansion--exclude)
                                    (cdr scansion--exclude) 0)))))))

(defun scansion--flush (buffer)
  "Refresh the pending changed region of BUFFER, if it still exists."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq scansion--timer nil)
      (when scansion-mode
        (pcase (scansion--take-pending)
          (`(,beg . ,end) (scansion--refresh-region beg end)))))))

;;;; Commands

(defun scansion-refresh ()
  "Recompute scansion overlays for the whole buffer."
  (interactive)
  (setq scansion--pending nil)
  (scansion--refresh-region (point-min) (point-max)))

(defun scansion--nucleus-at-point ()
  "Return the buffer position of the syllable nucleus nearest point."
  (let ((syllables (scansion--line-syllables))
        (pt (point)))
    (unless syllables
      (user-error "No syllables on this line"))
    (caar (sort syllables
                (lambda (a b)
                  (< (abs (- (car a) pt)) (abs (- (car b) pt))))))))

(defun scansion--refresh-line ()
  (scansion--refresh-region (line-beginning-position) (line-end-position)))

(defun scansion-toggle-at-point (&optional clear)
  "Toggle the stress mark of the syllable nearest point.
With prefix argument CLEAR, remove the local override instead."
  (interactive "P")
  (let* ((pos (scansion--nucleus-at-point))
         (current (cdr (assq pos (scansion--line-syllables)))))
    (scansion--set-local-override
     pos (unless clear (if (eq current 1) 0 1)))
    (scansion--refresh-line)))

(defun scansion-elide-at-point (&optional clear)
  "Elide (remove) the syllable nearest point, as in \"heav'n\" or \"o'er\".
With prefix argument CLEAR, remove the elision instead."
  (interactive "P")
  (let ((pos (if clear (point) (scansion--nucleus-at-point))))
    (scansion--set-local-override pos (unless clear 'elide))
    (scansion--refresh-line)))

(defun scansion-add-syllable-at-point ()
  "Add a syllable on the vowel at point, as in \"belovèd\" or \"wingèd\".
Point must be on a vowel letter that is not already a nucleus.  The
new syllable starts unstressed; use `scansion-toggle-at-point' to
change it, or clear it with \\[universal-argument] \
\\[scansion-toggle-at-point]."
  (interactive)
  (let ((ch (char-after)))
    (unless (and ch (scansion--vowel-p
                     (aref (scansion--normalize (char-to-string ch)) 0)))
      (user-error "Point is not on a vowel"))
    (when (assq (point) (scansion--line-syllables))
      (user-error "Already a syllable here"))
    (scansion--set-local-override (point) 0)
    (scansion--refresh-line)))

(defun scansion--word-at-point ()
  "Return the verse word at point, or nil."
  (save-excursion
    (skip-chars-backward "[:alpha:]'’")
    (when (looking-at scansion--word-regexp)
      (match-string-no-properties 0))))

(defun scansion-set-word (word pattern)
  "Globally override the stress PATTERN of WORD.
PATTERN is a digit string, one digit per syllable: 0 = unstressed,
1 = stressed, 2 = secondary.  Its length also sets the syllable
count.  An empty pattern removes the override.  Use
`customize-save-variable' on `scansion-stress-overrides' to persist
across sessions."
  (interactive
   (let* ((w (or (scansion--word-at-point) (read-string "Word: ")))
          (analysis (progn (scansion--load-cmudict)
                           (scansion--word-syllables w)))
          (current (mapconcat (lambda (s) (if s (number-to-string s) "x"))
                              (cdr analysis) "")))
     (list w (read-string
              (format "Stress pattern for %s (currently %s): "
                      w current)))))
  (let ((key (scansion--lookup-key (scansion--normalize word))))
    (setq scansion-stress-overrides
          (assoc-delete-all key scansion-stress-overrides))
    (unless (string-empty-p pattern)
      (unless (string-match-p "\\`[012]+\\'" pattern)
        (user-error "Pattern must contain only 0, 1, or 2"))
      (push (cons key pattern) scansion-stress-overrides)))
  (when scansion-mode (scansion-refresh)))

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
        (when (and scansion-allowed-modes
                   (not (apply #'derived-mode-p scansion-allowed-modes)))
          (setq scansion-mode nil)
          (user-error "scansion-mode: %s is not derived from %s (see `scansion-allowed-modes')"
                      major-mode
                      (mapconcat #'symbol-name scansion-allowed-modes ", ")))
        (add-hook 'after-change-functions #'scansion--after-change nil t)
        (add-hook 'post-command-hook #'scansion--post-command nil t)
        (when (derived-mode-p 'markdown-mode 'gfm-mode)
          (add-hook 'scansion-skip-line-functions
                    #'scansion-markdown-skip-p nil t))
        (scansion-refresh))
    (remove-hook 'after-change-functions #'scansion--after-change t)
    (remove-hook 'post-command-hook #'scansion--post-command t)
    (remove-hook 'scansion-skip-line-functions #'scansion-markdown-skip-p t)
    (when scansion--timer
      (cancel-timer scansion--timer)
      (setq scansion--timer nil))
    (when scansion--pending
      (set-marker (car scansion--pending) nil)
      (set-marker (cdr scansion--pending) nil)
      (setq scansion--pending nil))
    (dolist (cell scansion--syllable-overrides)
      (set-marker (car cell) nil))
    (setq scansion--syllable-overrides nil)
    (scansion--remove-overlays (point-min) (point-max))))

(provide 'scansion)
;;; scansion.el ends here
