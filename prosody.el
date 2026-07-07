;;; prosody.el --- Scansion and rhyme-scheme overlays for verse -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lee B. Cyrano

;; Author: Lee B. Cyrano <git@leebriskcyrano.com>
;; Assisted-by: Claude:claude-fable-5
;; Version: 0.4
;; Package-Requires: ((emacs "27.1"))
;; Keywords: wp, poetry, prosody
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

;; Umbrella for emacs-prosody.  `prosody-mode' toggles both
;; `scansion-mode' (metrical marks above each line) and `rhyme-mode'
;; (rhyme-scheme highlighting of line endings); each can also be used
;; on its own.

;;; Code:

(require 'scansion)
(require 'rhyme)

;;;###autoload
(define-minor-mode prosody-mode
  "Display scansion marks and rhyme-scheme highlights for verse.
Toggles `scansion-mode' and `rhyme-mode' together."
  :lighter ""
  (if prosody-mode
      (condition-case err
          (progn
            (scansion-mode 1)
            (rhyme-mode 1))
        (error (setq prosody-mode nil)
               (signal (car err) (cdr err))))
    (when scansion-mode (scansion-mode -1))
    (when rhyme-mode (rhyme-mode -1))))

(provide 'prosody)
;;; prosody.el ends here
