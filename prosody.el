;;; prosody.el --- Scansion and rhyme-scheme overlays for verse -*- lexical-binding: t; -*-

;; Author: Lee B. Cyrano <git@leebriskcyrano.com>
;; Version: 0.4
;; Package-Requires: ((emacs "27.1"))
;; Keywords: wp, poetry, prosody
;; URL: https://github.com/leebriskCyrano/emacs-prosody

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
