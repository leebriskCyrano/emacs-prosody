;;; scansion.el --- Line-by-line scansion overlays for verse -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lee B. Cyrano

;; Author: Lee B. Cyrano <git@leebriskcyrano.com>
;; Assisted-by: Claude:claude-fable-5
;; URL: https://github.com/leebriskCyrano/emacs-prosody

;; This file is part of emacs-prosody.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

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
;; On top of the lexical analysis sits a meter fit: the buffer's
;; dominant foot is inferred (see `scansion-meter'), each line is
;; fitted to it, and the marks show the fitted reading — function
;; words are promoted or demoted to their metrical positions (shown
;; in the `scansion-promoted' / `scansion-demoted' faces), while
;; syllables whose lexical stress genuinely resists the meter are
;; kept and flagged as substitutions (`scansion-substitution' face).
;; The display is a best fit, not an edited artifact: there are no
;; per-syllable override commands.
;;
;; `scansion-describe-line' names the best-fitting meter of the
;; current line (e.g. "iambic pentameter").

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'prosody-dict)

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

(defcustom scansion-guess-unknown t
  "If non-nil, guess stress for words missing from the dictionary.
Monosyllables are guessed stressed; polysyllables alternate starting
stressed.  If nil, unknown words are marked with `scansion-unknown-mark'.
Either way, the meter fit treats such syllables as free to move."
  :type 'boolean)

(defcustom scansion-meter 'auto
  "The meter that lines are fitted to.
`auto' infers the buffer's dominant foot; nil disables the meter fit,
showing plain lexical stress; an explicit foot pattern such as (0 1)
\(iamb) or (1 0 0) (dactyl) forces it."
  :type '(choice (const :tag "Infer from the buffer" auto)
                 (const :tag "No meter fit (lexical stress)" nil)
                 (repeat :tag "Explicit foot" (choice (const 0) (const 1)))))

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
verse they are usually weak positions.  The meter fit freely promotes
them into strong positions."
  :type '(repeat string))

;;;; Faces

(defface scansion-stressed
  '((t :inherit (bold font-lock-keyword-face)))
  "Face for stressed syllable marks.")

(defface scansion-unstressed
  '((t :inherit font-lock-comment-face))
  "Face for unstressed syllable marks.")

(defface scansion-unknown
  '((t :inherit warning))
  "Face for unknown syllable marks.")

(defface scansion-promoted
  '((t :inherit (italic scansion-stressed)))
  "Face for syllables the meter promotes into a strong position.")

(defface scansion-demoted
  '((t :inherit (italic scansion-unstressed)))
  "Face for syllables the meter demotes into a weak position.")

(defface scansion-substitution
  '((t :inherit (bold warning)))
  "Face for syllables whose lexical stress resists the meter.")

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

;;;; Syllabification (columns from spelling)

(defconst scansion--vowels '(?a ?e ?i ?o ?u ?y))

(defun scansion--vowel-p (ch)
  "Non-nil if CH is a vowel letter (y counts)."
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
\(Lesbia, Ophelia) and nonce words (frumious) are common.  The pairs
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

(defun scansion--vowelless-word (word key)
  "Analyze WORD spelled without vowels, as spoken letters often are.
\"c\" is one syllable (\"cee\") and \"tv\" two, though neither has a
vowel to hang a mark on; when the dictionary knows KEY, distribute
the syllables across the word's letters.  Returns nil for words the
dictionary does not know (\"hmm\")."
  (let* ((variants (and (prosody-dict-loaded-p)
                        (prosody-dict-stresses key)))
         (variant (and variants (scansion--choose-variant variants 1))))
    (when variant
      (list (cl-loop for i below (length variant)
                     collect (min i (1- (length word))))
            variant
            (if (cdr variant) 'poly 'mono)))))

(defun scansion--word-syllables (word)
  "Analyze WORD as it appears in the buffer.
Return (POSITIONS STRESSES CLASS): letter indices of syllable nuclei,
stress values (0, 1, 2, or nil for unknown) reconciled with the
dictionary's syllable count, and the word's evidence class for the
meter fit — `func' (monosyllabic function word), `mono' (other
monosyllable), `poly' (polysyllable), or `guess' (not in the
dictionary)."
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
    (if (not (or groups dropped))
        (scansion--vowelless-word word key)
      (let* ((variants (and (prosody-dict-loaded-p)
                            (prosody-dict-stresses key)))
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
             (func (and (= n 1) (member key scansion-function-words)))
             (stresses
              (cond
               (func '(0))
               (variant (scansion--fit variant n))
               ((= n 1) '(1))
               (scansion-guess-unknown
                (cl-loop for i below n collect (if (cl-evenp i) 1 0)))
               (t (make-list n nil))))
             (class (cond (func 'func)
                          ((null variant) 'guess)
                          ((= n 1) 'mono)
                          (t 'poly))))
        (list (mapcar #'car groups) stresses class))))))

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
Return a sorted list of (POS STRESS CLASS), one entry per syllable
nucleus: its buffer position, stress value (0, 1, 2, or nil), and the
evidence class from `scansion--word-syllables'."
  (let* ((bol (line-beginning-position))
         (eol (line-end-position))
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
          (`(,positions ,stresses ,class)
           (cl-loop for offset in positions
                    for stress in stresses
                    do (push (list (+ (match-beginning 0) offset) stress class)
                             result))))))
    (sort result #'car-less-than-car)))

;;;; Meter fitting

(defconst scansion--feet
  '(((0 1)   . "iambic")
    ((1 0)   . "trochaic")
    ((0 0 1) . "anapestic")
    ((1 0 0) . "dactylic"))
  "Foot patterns and their adjective names, in tie-breaking order.")

(defconst scansion--meter-names
  ["monometer" "dimeter" "trimeter" "tetrameter"
   "pentameter" "hexameter" "heptameter" "octameter"])

(defconst scansion--meter-costs
  '((meter         . 1.0)   ; reading a syllable against the template
    (func          . 0.5)   ; ...when it is a function word
    (mono          . 1.8)   ; ...a content monosyllable
    (poly-stressed . 3.0)   ; ...a polysyllable's stressed syllable
    (poly-weak     . 0.75)  ; ...a polysyllable's unstressed syllable
    (secondary     . 0.7)   ; ...a secondary stress
    (guess         . 0.05)  ; ...a guessed (out-of-dictionary) stress
    (inversion     . 2.0)   ; substituting a reversed foot
    (spondee       . 1.6)   ; substituting an all-stressed foot
    (pyrrhic       . 0.8)   ; substituting an all-unstressed foot
    (feminine      . 0.5)   ; extra unstressed syllable ending a line
    (catalexis     . 0.6))  ; truncated first or last foot
  "Relative costs used when fitting lines to a meter.
The fit weighs bending a syllable to the template (its evidence
weight, by word class) against letting it break the meter (a
substitution's prior).  Tuned against the For Better For Verse
corpus; see bench/bench.el.")

(defcustom scansion-meter-threshold 0.35
  "Mean fit cost per syllable above which no meter is inferred.
Buffers that fit no foot better than this (prose, free verse) are
displayed with plain lexical stress."
  :type 'number)

(defsubst scansion--cost (key)
  "Look up KEY in `scansion--meter-costs'."
  (cdr (assq key scansion--meter-costs)))

(defun scansion--evidence (stress class)
  "Cost of displaying a syllable against its lexical STRESS, given CLASS."
  (cond ((null stress) 0.0)
        ((eq class 'guess) (scansion--cost 'guess))
        ((eq stress 2) (scansion--cost 'secondary))
        ((eq class 'func) (scansion--cost 'func))
        ((eq class 'mono) (scansion--cost 'mono))
        ((eq stress 1) (scansion--cost 'poly-stressed))
        (t (scansion--cost 'poly-weak))))

(defun scansion--arrangements (foot n)
  "Candidate templates fitting N syllables to FOOT.
Return a list of (PRIOR FEET TEMPLATE): the arrangement's prior cost,
its conventional foot count, and a list of expected stresses (0/1) of
length N.  When N is not a multiple of the foot length, the line
either runs over into a partial final foot (a feminine ending if the
leftover expects no stress, a catalectic close if it does) or drops
the start of its first foot (a headless opening)."
  (let* ((flen (length foot))
         (feet (/ n flen))
         (r (mod n flen))
         (template (lambda (offset)
                     (cl-loop for i below n
                              collect (nth (mod (+ i offset) flen) foot)))))
    (if (zerop r)
        (list (list 0.0 feet (funcall template 0)))
      (let ((tail (cl-subseq foot 0 r)))
        (list (if (memq 1 tail)
                  (list (scansion--cost 'catalexis) (1+ feet)
                        (funcall template 0))
                (list (scansion--cost 'feminine) (max 1 feet)
                      (funcall template 0)))
              (list (scansion--cost 'catalexis) (1+ feet)
                    (funcall template (- flen r))))))))

(defun scansion--foot-fit (tchunk schunk)
  "Fit one foot: TCHUNK is the expected stresses, SCHUNK the syllables.
Each syllable is (POS STRESS CLASS).  Consider the template and the
classical substitutions (inversion, spondee, pyrrhic); return
\(COST . MARKS) for the cheapest, where MARKS is a list of
\(POS STRESS RELATION) — STRESS as displayed, RELATION one of
`agree', `promoted', `demoted', or `clash' (kept against the meter)."
  (let ((candidates
         (list (cons 0.0 tchunk)
               (cons (scansion--cost 'inversion) (reverse tchunk))
               (cons (scansion--cost 'spondee) (make-list (length tchunk) 1))
               (cons (scansion--cost 'pyrrhic) (make-list (length tchunk) 0))))
        (best-cost 1.0e+INF)
        (best nil))
    (pcase-dolist (`(,prior . ,real) candidates)
      (let ((cost prior)
            (marks nil))
        (cl-loop for (pos stress class) in schunk
                 for r in real
                 for tmpl in tchunk
                 for lex = (pcase stress (2 1) (s s))
                 do (push
                     (cond
                      ((null lex)         ; no evidence: read as fitted
                       (list pos r 'agree))
                      ((eql lex r)        ; fitted reading keeps the lexis
                       (list pos stress (if (eql r tmpl) 'agree 'clash)))
                      (t                  ; fitted reading bends the lexis
                       (cl-incf cost (scansion--evidence stress class))
                       (list pos r (if (eql r 1) 'promoted 'demoted))))
                     marks))
        (when (< cost best-cost)
          (setq best-cost cost
                best (nreverse marks)))))
    (cons best-cost best)))

(defun scansion--fit-line (sylls foot)
  "Fit SYLLS, a list of (POS STRESS CLASS), to FOOT.
Return (COST FEET MARKS): the total fit cost, the conventional foot
count, and per-syllable marks as in `scansion--foot-fit'."
  (let ((flen (length foot))
        (best-cost 1.0e+INF)
        (best-feet 0)
        (best-marks nil))
    (pcase-dolist (`(,prior ,feet ,template) (scansion--arrangements
                                              foot (length sylls)))
      (let ((cost prior)
            (marks nil)
            (ts template)
            (ss sylls))
        (while ss
          (pcase-let ((`(,c . ,m) (scansion--foot-fit (seq-take ts flen)
                                                      (seq-take ss flen))))
            (cl-incf cost c)
            (setq marks (nconc marks m)
                  ts (nthcdr flen ts)
                  ss (nthcdr flen ss))))
        (when (< cost best-cost)
          (setq best-cost cost best-feet feet best-marks marks))))
    (list best-cost best-feet best-marks)))

(defun scansion--all-line-syllables ()
  "Collect `scansion--line-syllables' for every line of the buffer."
  (let (acc)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((sylls (scansion--line-syllables)))
          (when sylls (push sylls acc)))
        (forward-line 1)))
    (nreverse acc)))

(defun scansion--detect-meter (lines)
  "Pick the foot that best fits LINES (lists of syllables), or nil.
Returns nil when nothing beats `scansion-meter-threshold' per
syllable — prose and free verse get no meter fit."
  (let ((nsyll (apply #'+ (mapcar #'length lines)))
        (best nil)
        (best-score scansion-meter-threshold))
    (when (> nsyll 0)
      (pcase-dolist (`(,foot . ,_name) scansion--feet)
        (let ((total 0.0))
          (dolist (sylls lines)
            (cl-incf total (car (scansion--fit-line sylls foot))))
          (let ((score (/ total nsyll)))
            (when (< score best-score)
              (setq best foot best-score score))))))
    best))

(defvar-local scansion--meter-cache 'unset
  "The buffer's inferred foot, nil for none, or `unset' if stale.")

(defun scansion--current-meter ()
  "The foot lines are fitted to, per `scansion-meter'; nil for none."
  (cond ((not (eq scansion-meter 'auto)) scansion-meter)
        ((not (eq scansion--meter-cache 'unset)) scansion--meter-cache)
        (t (setq scansion--meter-cache
                 (scansion--detect-meter (scansion--all-line-syllables))))))

;;;; Rendering

(defun scansion--line-mark-string ()
  "Return the propertized mark string for the current line, or nil.
Shows the meter-fitted reading when a meter applies (see
`scansion-meter'), plain lexical stress otherwise.  Columns are
display columns, so tabs and wide characters align."
  (let ((sylls (scansion--line-syllables)))
    (when sylls
      (let* ((foot (scansion--current-meter))
             (fitted (if foot
                         (nth 2 (scansion--fit-line sylls foot))
                       (mapcar (pcase-lambda (`(,pos ,stress ,_class))
                                 (list pos stress 'agree))
                               sylls)))
             (cells nil))
        (save-excursion
          (pcase-dolist (`(,pos ,stress ,relation) fitted)
            (goto-char pos)
            (push (list (current-column) stress relation) cells)))
        (let ((marks (make-string (1+ (caar cells)) ?\s)))
          (pcase-dolist (`(,col ,stress ,relation) cells)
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
              (pcase relation
                ('promoted (setq face 'scansion-promoted))
                ('demoted (setq face 'scansion-demoted))
                ('clash (setq face 'scansion-substitution)))
              (aset marks col char)
              (put-text-property col (1+ col) 'face face marks)))
          marks)))))

(defvar scansion-mode)

(defun scansion--remove-overlays (start end)
  "Delete scansion overlays between START and END."
  (remove-overlays start end 'scansion t))

(defun scansion--refresh-region (beg end)
  "Rebuild scansion overlays for the lines touching BEG..END."
  (prosody-dict-load)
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
  "Schedule an idle-time flush of the pending changed region."
  (when scansion--timer
    (cancel-timer scansion--timer))
  (setq scansion--timer
        (run-with-idle-timer scansion-idle-delay nil
                             #'scansion--flush (current-buffer))))

(defun scansion--after-change (beg end _len)
  "Track the buffer change BEG..END for refresh."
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
  "Refresh the pending changed region of BUFFER, if it still exists.
Re-detects the buffer's meter first; if it changed, every line's fit
changes with it, so the whole buffer is refreshed."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq scansion--timer nil)
      (when scansion-mode
        (pcase (scansion--take-pending)
          (`(,beg . ,end)
           (if (not (eq scansion-meter 'auto))
               (scansion--refresh-region beg end)
             (let ((old scansion--meter-cache))
               (setq scansion--meter-cache 'unset)
               (if (equal (scansion--current-meter) old)
                   (scansion--refresh-region beg end)
                 (scansion--refresh-region (point-min) (point-max)))))))))))

;;;; Commands

(defun scansion-refresh ()
  "Recompute the meter and scansion overlays for the whole buffer."
  (interactive)
  (setq scansion--pending nil)
  (setq scansion--meter-cache 'unset)
  (scansion--refresh-region (point-min) (point-max)))

(defun scansion-describe-line ()
  "Describe the syllable count and best-fitting meter of the current line."
  (interactive)
  (let* ((sylls (scansion--line-syllables))
         (n (length sylls)))
    (if (zerop n)
        (message "No syllables on this line")
      (let ((best-cost 1.0e+INF)
            best-name best-feet best-marks)
        (pcase-dolist (`(,foot . ,name) scansion--feet)
          (pcase-let ((`(,cost ,feet ,marks) (scansion--fit-line sylls foot)))
            (when (and (< cost best-cost)
                       (<= feet (length scansion--meter-names)))
              (setq best-cost cost best-name name
                    best-feet feet best-marks marks))))
        (if (null best-name)
            (message "%d syllables" n)
          (let ((clashes (cl-count 'clash best-marks
                                   :key (lambda (m) (nth 2 m)))))
            (message "%d syllables — %s %s%s" n best-name
                     (aref scansion--meter-names (1- best-feet))
                     (if (zerop clashes) ""
                       (format " (%d substitution%s)" clashes
                               (if (= clashes 1) "" "s"))))))))))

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
    (unless (bound-and-true-p rhyme-mode)   ; rhyme-mode shares this hook
      (remove-hook 'scansion-skip-line-functions #'scansion-markdown-skip-p t))
    (when scansion--timer
      (cancel-timer scansion--timer)
      (setq scansion--timer nil))
    (when scansion--pending
      (set-marker (car scansion--pending) nil)
      (set-marker (cdr scansion--pending) nil)
      (setq scansion--pending nil))
    (setq scansion--meter-cache 'unset)
    (scansion--remove-overlays (point-min) (point-max))))

(provide 'scansion)
;;; scansion.el ends here
