;;; rhyme.el --- Rhyme-scheme highlighting for verse -*- lexical-binding: t; -*-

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

;; `rhyme-mode' is a minor mode that detects the rhyme scheme of verse
;; and highlights it: line-final words that rhyme share a color, and
;; the scheme letter is shown after each rhyming line:
;;
;;    I wandered lonely as a cloud                    A
;;    That floats on high o'er vales and hills,       B
;;    When all at once I saw a crowd,                 A
;;    A host, of golden daffodils;                    B
;;
;; Two line endings rhyme perfectly when they share a rime — the
;; phones from the last stressed vowel to the end of the word, per
;; the CMU Pronouncing Dictionary — and lie within
;; `rhyme-max-distance' verse lines of each other.  Groups chain
;; transitively, so schemes whose repetitions span farther than any
;; single link (terza rima, villanelle refrains) still connect.
;;
;; Line endings with no perfect partner are then matched more loosely
;; (see `rhyme-kinds'), and the display shows what kind of rhyme each
;; is: perfect rhymes get an uppercase scheme letter and a plain
;; color; slant rhymes — assonance (shared vowel: "lake"/"fate") and
;; consonance (shared final consonants: "love"/"move") — get a
;; lowercase letter and a wavy underline; eye rhymes (spelling only:
;; "cough"/"bough") a lowercase letter and a straight underline.
;; Lines with no rhyme partner at all are left unmarked, so a buffer
;; of blank verse shows nothing.
;;
;; `rhyme-describe' echoes the scheme ("ABAB CDCD EFEF GG").
;;
;; No keybindings are defined; bind the commands as you see fit.

;;; Code:

(require 'cl-lib)
(require 'prosody-dict)
(require 'scansion)

(defgroup rhyme nil
  "Highlight the rhyme scheme of verse."
  :group 'wp
  :prefix "rhyme-")

;;;; Customization

(defcustom rhyme-max-distance 6
  "Maximum distance in verse lines between directly linked endings.
Blank and skipped lines do not count.  Rhyme groups chain through
intermediate lines, so a scheme may span farther than this overall;
only each individual link is bounded."
  :type 'integer)

(defcustom rhyme-show-letters t
  "If non-nil, show the scheme letter (A, B, ...) after each rhyming line."
  :type 'boolean)

(defcustom rhyme-idle-delay 0.3
  "Seconds of idle time before recomputing the scheme after an edit.
Rhyme grouping is nonlocal (an edit to one line can reletter the whole
poem), so edits trigger a whole-buffer recomputation after this pause
rather than a per-keystroke refresh."
  :type 'number)

(defcustom rhyme-allowed-modes '(text-mode)
  "Major modes (including derivatives) where `rhyme-mode' may enable.
The default, `text-mode', covers plain text, Markdown, and Org.
Set to nil to allow rhyme detection in any buffer."
  :type '(repeat symbol))

(defcustom rhyme-kinds '(perfect assonance consonance eye)
  "Kinds of rhyme to detect, in order of strength.
Perfect rhymes (identical rime) form groups first; endings left
without a partner are then joined to their nearest match by
assonance (same final stressed vowel), consonance (same final
consonants), or eye rhyme (same spelling from the last vowel).
Slant matching considers only masculine rimes — a one-syllable
tail — so weak polysyllabic coincidences do not link."
  :type '(set (const perfect) (const assonance)
              (const consonance) (const eye)))

;;;; Faces

(defface rhyme-1 '((t :inherit font-lock-keyword-face))
  "Face for the first rhyme group.")
(defface rhyme-2 '((t :inherit font-lock-string-face))
  "Face for the second rhyme group.")
(defface rhyme-3 '((t :inherit font-lock-type-face))
  "Face for the third rhyme group.")
(defface rhyme-4 '((t :inherit font-lock-function-name-face))
  "Face for the fourth rhyme group.")
(defface rhyme-5 '((t :inherit font-lock-constant-face))
  "Face for the fifth rhyme group.")
(defface rhyme-6 '((t :inherit font-lock-variable-name-face))
  "Face for the sixth rhyme group.")
(defface rhyme-7 '((t :inherit font-lock-builtin-face))
  "Face for the seventh rhyme group.")
(defface rhyme-8 '((t :inherit font-lock-preprocessor-face))
  "Face for the eighth rhyme group.")

(defconst rhyme--face-count 8
  "Number of rhyme-N faces; groups beyond this cycle.")

(defface rhyme-slant '((t :underline (:style wave)))
  "Face marking a slant rhyme (assonance or consonance).
Combined with the group's rhyme-N color face.")

(defface rhyme-eye '((t :underline t))
  "Face marking an eye rhyme.
Combined with the group's rhyme-N color face.")

;;;; Word analysis

(defun rhyme--spelling-string (norm)
  "Spelling rime of NORM: letters from the last vowel group to the end.
Silent-e spelling rules apply, so \"love\" and \"prove\" both give
\"ove\".  Returns nil for words with no vowels."
  (let ((groups (car (scansion--silent-adjust
                      norm (scansion--vowel-groups norm)))))
    (when groups
      (substring norm (caar (last groups))))))

(defun rhyme--word-rimes (word)
  "Rime strings of WORD: from the dictionary, or a spelling fallback.
Fallback rimes are prefixed with \"~\" so they can only ever match
another spelling fallback, never a dictionary rime."
  (let* ((norm (scansion--normalize word))
         (key (scansion--lookup-key norm)))
    (or (prosody-dict-rimes key)
        (let ((spell (rhyme--spelling-string norm)))
          (and spell (list (concat "~" spell)))))))

;;;; Line endings

(cl-defstruct (rhyme--ending (:constructor rhyme--make-ending))
  beg end rimes spell group kind)

(defun rhyme--line-endings ()
  "Collect the line-final words of the buffer, in order.
Return a list of `rhyme--ending' structs with rimes and spelling
rimes resolved; the group and kind slots are nil."
  (let ((acc nil))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((eol (line-end-position)))
          (unless (save-excursion
                    (run-hook-with-args-until-success
                     'scansion-skip-line-functions))
            (let (beg end)
              (while (re-search-forward scansion--word-regexp eol t)
                (setq beg (match-beginning 0) end (match-end 0)))
              (when beg
                (let ((word (buffer-substring-no-properties beg end)))
                  (push (rhyme--make-ending
                         :beg beg :end end
                         :rimes (rhyme--word-rimes word)
                         :spell (rhyme--spelling-string
                                 (scansion--normalize word)))
                        acc))))))
        (forward-line 1)))
    (nreverse acc)))

;;;; Rhyme kinds

(defun rhyme--vowel-phone-p (tok)
  "Non-nil if TOK is a cmudict vowel phone (they start with a vowel)."
  (memq (aref tok 0) '(?A ?E ?I ?O ?U)))

(defun rhyme--masculine (rimes)
  "The (NUCLEUS . CODA) splits of the one-syllable members of RIMES.
CODA is nil when the rime is bare.  Spelling fallbacks and feminine
rimes (more than one vowel) are excluded: slant rhyme on an
unstressed polysyllabic tail is too weak a signal."
  (let (acc)
    (dolist (r rimes)
      (unless (string-prefix-p "~" r)
        (let ((toks (split-string r " ")))
          (when (= 1 (cl-count-if #'rhyme--vowel-phone-p toks))
            (push (cons (car toks)
                        (and (cdr toks)
                             (mapconcat #'identity (cdr toks) " ")))
                  acc)))))
    acc))

(defun rhyme--kind (e1 e2)
  "How endings E1 and E2 rhyme, per `rhyme-kinds', or nil.
One of `perfect' (same rime), `assonance' (same final stressed
vowel), `consonance' (same final consonants), or `eye' (same
spelling)."
  (let* ((r1 (rhyme--ending-rimes e1))
         (r2 (rhyme--ending-rimes e2))
         (inter (cl-intersection r1 r2 :test #'equal))
         (m1 (rhyme--masculine r1))
         (m2 (rhyme--masculine r2)))
    (cond
     ((and (memq 'perfect rhyme-kinds)
           (cl-find-if-not (lambda (r) (string-prefix-p "~" r)) inter))
      'perfect)
     ((and (memq 'assonance rhyme-kinds)
           (cl-intersection (mapcar #'car m1) (mapcar #'car m2)
                            :test #'equal))
      'assonance)
     ((and (memq 'consonance rhyme-kinds)
           (cl-intersection (delq nil (mapcar #'cdr m1))
                            (delq nil (mapcar #'cdr m2))
                            :test #'equal))
      'consonance)
     ((and (memq 'eye rhyme-kinds)
           (or inter                    ; spelling-fallback rimes matched
               (and (rhyme--ending-spell e1)
                    (equal (rhyme--ending-spell e1)
                           (rhyme--ending-spell e2)))))
      'eye))))

;;;; Grouping

(defun rhyme--assign-groups (endings)
  "Assign group numbers and kinds to ENDINGS, a list of `rhyme--ending's.
Perfect rhymes within `rhyme-max-distance' of each other (by position
in ENDINGS) join transitively first; endings still alone are then
attached to their nearest slant or eye match.  Groups with two or
more members get numbers by order of first appearance; lone endings
keep nil group and kind slots.  Returns ENDINGS."
  (let* ((v (vconcat endings))
         (n (length v))
         (parent (make-vector n 0)))
    (dotimes (i n) (aset parent i i))
    (cl-labels ((root (i)
                  (while (/= i (aref parent i))
                    (aset parent i (aref parent (aref parent i)))
                    (setq i (aref parent i)))
                  i)
                (sizes ()
                  (let ((table (make-hash-table :test 'eql)))
                    (dotimes (i n)
                      (cl-incf (gethash (root i) table 0)))
                    table)))
      ;; Perfect groups first: they are transitive and unambiguous.
      (dotimes (i n)
        (let ((ei (aref v i)))
          (cl-loop for j from (1+ i)
                   to (min (1- n) (+ i rhyme-max-distance))
                   when (eq (rhyme--kind ei (aref v j)) 'perfect)
                   do (aset parent (root j) (root i)))))
      (let ((size (sizes)))
        (dotimes (i n)
          (when (>= (gethash (root i) size 2) 2)
            (setf (rhyme--ending-kind (aref v i)) 'perfect)))
        ;; Attach the leftovers to their nearest slant or eye match.
        (dotimes (i n)
          (unless (rhyme--ending-kind (aref v i))
            (cl-block scan
              (cl-loop
               for d from 1 to rhyme-max-distance
               do (dolist (j (list (- i d) (+ i d)))
                    (when (and (>= j 0) (< j n))
                      (let ((kind (rhyme--kind (aref v i) (aref v j))))
                        (when (and kind (not (eq kind 'perfect)))
                          (setf (rhyme--ending-kind (aref v i)) kind)
                          (unless (rhyme--ending-kind (aref v j))
                            (setf (rhyme--ending-kind (aref v j)) kind))
                          (aset parent (root j) (root i))
                          (cl-return-from scan))))))))))
      ;; Number the groups that ended up with company.
      (let ((size (sizes))
            (numbers (make-hash-table :test 'eql))
            (next 0))
        (dotimes (i n)
          (let ((r (root i)))
            (if (< (gethash r size) 2)
                (setf (rhyme--ending-kind (aref v i)) nil)
              (let ((num (gethash r numbers)))
                (unless num
                  (setq num next next (1+ next))
                  (puthash r num numbers))
                (setf (rhyme--ending-group (aref v i)) num))))))))
  endings)

(defun rhyme--letter (n)
  "Scheme letter for group number N: A..Z, then AA, AB, ..."
  (let ((s ""))
    (setq n (1+ n))
    (while (> n 0)
      (setq s (concat (string (+ ?A (mod (1- n) 26))) s)
            n (/ (1- n) 26)))
    s))

;;;; Rendering

(defun rhyme--group-face (group)
  "The rhyme-N face for GROUP, cycling past `rhyme--face-count'."
  (intern (format "rhyme-%d" (1+ (mod group rhyme--face-count)))))

(defun rhyme--kind-letter (group kind)
  "Scheme letter for GROUP as KIND: uppercase perfect, lowercase slant."
  (let ((letter (rhyme--letter group)))
    (if (eq kind 'perfect) letter (downcase letter))))

(defun rhyme--kind-face (face kind)
  "Face spec for a word highlighted with FACE as KIND of rhyme.
Perfect rhymes are plain; slant rhymes (assonance, consonance) add
`rhyme-slant'; eye rhymes add `rhyme-eye'."
  (pcase kind
    ('perfect face)
    ('eye (list 'rhyme-eye face))
    (_ (list 'rhyme-slant face))))

(defun rhyme--refresh ()
  "Recompute rhyme overlays for the whole buffer."
  (prosody-dict-load)
  (remove-overlays (point-min) (point-max) 'rhyme t)
  (save-excursion
    (dolist (e (rhyme--assign-groups (rhyme--line-endings)))
      (let ((group (rhyme--ending-group e))
            (kind (rhyme--ending-kind e)))
        (when group
          (let ((face (rhyme--group-face group))
                (ov (make-overlay (rhyme--ending-beg e)
                                  (rhyme--ending-end e))))
            (overlay-put ov 'rhyme t)
            (overlay-put ov 'face (rhyme--kind-face face kind))
            (when rhyme-show-letters
              (goto-char (rhyme--ending-end e))
              (let ((lov (make-overlay (line-end-position)
                                       (line-end-position))))
                (overlay-put lov 'rhyme t)
                (overlay-put lov 'after-string
                             (concat "  " (propertize
                                           (rhyme--kind-letter group kind)
                                           'face face)))))))))))

;;;; Change tracking: idle whole-buffer recomputation

(defvar rhyme-mode)

(defvar-local rhyme--timer nil)

(defun rhyme--flush (buffer)
  "Recompute BUFFER's rhyme overlays, if it still exists."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq rhyme--timer nil)
      (when rhyme-mode
        (rhyme--refresh)))))

(defun rhyme--after-change (_beg _end _len)
  "Schedule an idle-time recomputation after a buffer change."
  (when rhyme-mode
    (when rhyme--timer
      (cancel-timer rhyme--timer))
    (setq rhyme--timer
          (run-with-idle-timer rhyme-idle-delay nil
                               #'rhyme--flush (current-buffer)))))

;;;; Commands

(defun rhyme-refresh ()
  "Recompute the rhyme scheme of the whole buffer."
  (interactive)
  (rhyme--refresh))

(defun rhyme-describe ()
  "Echo the detected rhyme scheme, with `-' for unrhymed lines.
Perfect rhymes are uppercase, slant and eye rhymes lowercase; stanza
breaks are shown as spaces: \"ABAB CDCD EFEF GG\"."
  (interactive)
  (prosody-dict-load)
  (let ((endings (rhyme--assign-groups (rhyme--line-endings)))
        (parts nil)
        (prev-end nil))
    (dolist (e endings)
      (when (and prev-end
                 (string-match-p
                  "\n[ \t]*\n"
                  (buffer-substring-no-properties prev-end
                                                  (rhyme--ending-beg e))))
        (push " " parts))
      (push (if (rhyme--ending-group e)
                (rhyme--kind-letter (rhyme--ending-group e)
                                    (rhyme--ending-kind e))
              "-")
            parts)
      (setq prev-end (rhyme--ending-end e)))
    (if (null parts)
        (message "No line endings found")
      (message "%s" (apply #'concat (nreverse parts))))))

;;;; Minor mode

;;;###autoload
(define-minor-mode rhyme-mode
  "Highlight the rhyme scheme of line endings in verse."
  :lighter " ABA"
  (if rhyme-mode
      (progn
        (when (and rhyme-allowed-modes
                   (not (apply #'derived-mode-p rhyme-allowed-modes)))
          (setq rhyme-mode nil)
          (user-error "rhyme-mode: %s is not derived from %s (see `rhyme-allowed-modes')"
                      major-mode
                      (mapconcat #'symbol-name rhyme-allowed-modes ", ")))
        (add-hook 'after-change-functions #'rhyme--after-change nil t)
        (when (derived-mode-p 'markdown-mode 'gfm-mode)
          (add-hook 'scansion-skip-line-functions
                    #'scansion-markdown-skip-p nil t))
        (rhyme--refresh))
    (remove-hook 'after-change-functions #'rhyme--after-change t)
    (unless (bound-and-true-p scansion-mode)  ; scansion-mode shares this hook
      (remove-hook 'scansion-skip-line-functions #'scansion-markdown-skip-p t))
    (when rhyme--timer
      (cancel-timer rhyme--timer)
      (setq rhyme--timer nil))
    (remove-overlays (point-min) (point-max) 'rhyme t)))

(provide 'rhyme)
;;; rhyme.el ends here
