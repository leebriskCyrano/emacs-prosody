;;; prosody-dict.el --- Shared CMU dictionary for prosody modes -*- lexical-binding: t; -*-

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

;; Loads the CMU Pronouncing Dictionary once, for use by both
;; `scansion-mode' and `rhyme-mode'.  Each word maps to its
;; pronunciation variants; each variant records the stress pattern
;; (for scansion) and the rime — the phones from the last stressed
;; vowel to the end of the word, which is what two words must share
;; to rhyme.
;;
;; The dictionary file is found next to this library (cmudict.dict or
;; cmudict.dict.gz, when vendored), at `prosody-dict-download-file',
;; or at an explicitly customized `prosody-cmudict-file'.  If it is
;; nowhere to be found, the first use offers to download it from a
;; pinned upstream commit, verified against a SHA-256 checksum.

;;; Code:

(require 'seq)

(defgroup prosody nil
  "Prosody tools for verse: scansion and rhyme."
  :group 'wp
  :prefix "prosody-")

(define-obsolete-variable-alias 'scansion-cmudict-file
  'prosody-cmudict-file "0.3")

(defcustom prosody-cmudict-file nil
  "Path to the CMU pronouncing dictionary file, or nil to find it.
When nil, the dictionary is looked for next to this library
\(cmudict.dict, then cmudict.dict.gz), then at
`prosody-dict-download-file'; if none exists, the first use offers
to download it (see `prosody-dict-download')."
  :type '(choice (const :tag "Find automatically" nil) file))

(defcustom prosody-cmudict-url
  "https://raw.githubusercontent.com/cmusphinx/cmudict/0f8072f814306c5ee4fbf992ed853601b12c01f9/cmudict.dict"
  "URL to download the CMU pronouncing dictionary from.
Pinned to an upstream commit so that the download matches
`prosody-cmudict-sha256' and its format matches the parser."
  :type 'string)

(defcustom prosody-cmudict-sha256
  "81917843c7f44ce2b094ac63873c2c7a4cf802040792c455ba3ca406891c3d22"
  "Expected SHA-256 of the downloaded dictionary.
Set to nil to skip verification (needed if you point
`prosody-cmudict-url' somewhere else)."
  :type '(choice (const :tag "Skip verification" nil) string))

(defconst prosody-dict--directory
  (file-name-directory (or load-file-name buffer-file-name
                           default-directory))
  "Directory this library was loaded from, where a vendored dict may sit.")

(defvar prosody-dict-download-file
  (expand-file-name "prosody/cmudict.dict" user-emacs-directory)
  "Where `prosody-dict-download' saves the dictionary.")

(defvar prosody-dict--table nil
  "Hash table mapping words to lists of pronunciation variants.
Each variant is a cons (STRESSES . RIME).  STRESSES is a list of
stress numbers (0, 1, or 2), one per syllable, in pronunciation
order.  RIME is a string of phones from the last stressed vowel to
the end of the word, stress digits stripped (\"IY DH\" for
\"breathe\"); words whose rimes are `equal' rhyme.")

(defconst prosody-dict--contractions
  '(("o'er"     "AO1 R")
    ("e'er"     "EH1 R")
    ("ne'er"    "N EH1 R")
    ("e'en"     "IY1 N")
    ("howe'er"  "HH AW0 EH1 R")
    ("whate'er" "W AH0 T EH1 R")
    ("whene'er" "W EH0 N EH1 R")
    ("where'er" "W EH0 R EH1 R")
    ("soe'er"   "S OW0 EH1 R"))
  "Poetic contractions absent from cmudict: (WORD PHONES...).")

(defun prosody-dict--parse-phones (phones)
  "Parse PHONES, a string like \"B R IY1 DH\", into (STRESSES . RIME).
Return nil if PHONES contains no vowel.  The rime runs from the last
vowel with primary or secondary stress (or the last vowel, for words
with none) to the end."
  (let ((tokens (split-string phones))
        (stresses nil)
        (nucleus -1) (last-vowel -1) (i 0))
    (dolist (tok tokens)
      (let ((c (aref tok (1- (length tok)))))
        (when (memq c '(?0 ?1 ?2))
          (push (- c ?0) stresses)
          (setq last-vowel i)
          (unless (eq c ?0) (setq nucleus i))))
      (setq i (1+ i)))
    (when stresses
      (cons (nreverse stresses)
            (mapconcat
             (lambda (tok)
               (if (memq (aref tok (1- (length tok))) '(?0 ?1 ?2))
                   (substring tok 0 -1)
                 tok))
             (nthcdr (if (>= nucleus 0) nucleus last-vowel) tokens)
             " ")))))

(defun prosody-dict-download ()
  "Download the CMU pronouncing dictionary to `prosody-dict-download-file'.
The download is verified against `prosody-cmudict-sha256' and
installed atomically, so an interrupted or corrupt transfer never
leaves a broken dictionary behind.  Returns the file name."
  (interactive)
  (require 'url)
  (let* ((file prosody-dict-download-file)
         (dir (file-name-directory file))
         tmp)
    (make-directory dir t)
    ;; Temp file in the target directory, so the rename is atomic.
    (setq tmp (make-temp-file (expand-file-name "cmudict-" dir)))
    (unwind-protect
        (progn
          (message "prosody: downloading cmudict from %s..."
                   prosody-cmudict-url)
          (url-copy-file prosody-cmudict-url tmp t)
          (when prosody-cmudict-sha256
            (let ((hash (with-temp-buffer
                          (set-buffer-multibyte nil)
                          (insert-file-contents-literally tmp)
                          (secure-hash 'sha256 (current-buffer)))))
              (unless (equal hash prosody-cmudict-sha256)
                (error "Downloaded cmudict fails its checksum (got %s); not installed"
                       hash))))
          (rename-file tmp file t)
          (message "prosody: cmudict saved to %s" file)
          file)
      (when (file-exists-p tmp)
        (delete-file tmp)))))

(defun prosody-dict--file ()
  "Return the dictionary file to load, offering to download it if missing."
  (cond
   (prosody-cmudict-file
    (if (file-readable-p prosody-cmudict-file)
        prosody-cmudict-file
      (user-error "Cannot read cmudict at %s (see `prosody-cmudict-file')"
                  prosody-cmudict-file)))
   ((seq-find #'file-readable-p
              (list (expand-file-name "cmudict.dict" prosody-dict--directory)
                    (expand-file-name "cmudict.dict.gz" prosody-dict--directory)
                    prosody-dict-download-file)))
   ((and (not noninteractive)
         (y-or-n-p (format "No cmudict.dict found; download it (3.5 MB) from %s? "
                           prosody-cmudict-url)))
    (prosody-dict-download))
   (t
    (user-error "No cmudict.dict found; run M-x prosody-dict-download or set `prosody-cmudict-file'"))))

(defun prosody-dict-load ()
  "Load the CMU dictionary into `prosody-dict--table' if not yet loaded.
On first use, may prompt to download the dictionary; see
`prosody-cmudict-file'."
  (unless prosody-dict--table
    (let ((file (prosody-dict--file)))
      (message "prosody: loading CMU dictionary...")
      (let ((dict (make-hash-table :test 'equal :size 140000))
            (rimes (make-hash-table :test 'equal)))
        (with-temp-buffer
          (insert-file-contents file)
          (while (not (eobp))
            (when (looking-at
                   "\\([a-z][a-z'._-]*\\)\\(?:([0-9]+)\\)? \\([^#\n]+\\)")
              (let* ((word (match-string 1))
                     (variant (prosody-dict--parse-phones (match-string 2))))
                (when variant
                  ;; Share one string per distinct rime.
                  (setcdr variant (or (gethash (cdr variant) rimes)
                                      (puthash (cdr variant) (cdr variant)
                                               rimes)))
                  (puthash word
                           (nconc (gethash word dict) (list variant))
                           dict))))
            (forward-line 1)))
        (pcase-dolist (`(,word . ,phones) prosody-dict--contractions)
          (puthash word (mapcar #'prosody-dict--parse-phones phones) dict))
        (setq prosody-dict--table dict)))
    (message "prosody: loaded %d words" (hash-table-count prosody-dict--table))))

(defun prosody-dict-loaded-p ()
  "Non-nil if the dictionary has been loaded."
  (and prosody-dict--table t))

(defun prosody-dict-variants (key)
  "Return the pronunciation variants of KEY: a list of (STRESSES . RIME).
KEY is a normalized word with edge apostrophes trimmed."
  (and prosody-dict--table (gethash key prosody-dict--table)))

(defun prosody-dict-stresses (key)
  "Return the stress patterns of KEY, a list of stress-number lists."
  (mapcar #'car (prosody-dict-variants key)))

(defun prosody-dict-rimes (key)
  "Return the distinct rimes of KEY, a list of phone strings."
  (delete-dups (mapcar #'cdr (prosody-dict-variants key))))

(provide 'prosody-dict)
;;; prosody-dict.el ends here
