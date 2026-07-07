;;; rhyme-test.el --- Tests for rhyme.el and prosody-dict.el -*- lexical-binding: t; -*-

;; Usage: emacs -Q --batch -L . -l test/rhyme-test.el \
;;          -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'prosody)

(prosody-dict-load)

;;;; prosody-dict

(ert-deftest prosody-dict-parse-phones-basic ()
  (should (equal (prosody-dict--parse-phones "S IY1")
                 '((1) . "IY")))
  (should (equal (prosody-dict--parse-phones "B R IY1 DH")
                 '((1) . "IY DH"))))

(ert-deftest prosody-dict-parse-phones-secondary-stress ()
  ;; The rime starts at the last vowel with stress 1 *or* 2.
  (should (equal (prosody-dict--parse-phones "AA1 R D V AA2 R K")
                 '((1 2) . "AA R K"))))

(ert-deftest prosody-dict-parse-phones-unstressed-word ()
  ;; No stressed vowel: fall back to the last vowel.
  (should (equal (prosody-dict--parse-phones "AH0 V")
                 '((0) . "AH V"))))

(ert-deftest prosody-dict-parse-phones-no-vowel ()
  (should (null (prosody-dict--parse-phones "HH M"))))

(ert-deftest prosody-dict-stresses-match-old-format ()
  (should (member '(1) (prosody-dict-stresses "see")))
  (should (member '(0 1) (prosody-dict-stresses "howe'er"))))

;;;; Dictionary file resolution

(ert-deftest prosody-dict-file-explicit-path-must-be-readable ()
  (let ((prosody-cmudict-file "/nonexistent/cmudict.dict"))
    (should-error (prosody-dict--file) :type 'user-error)))

(ert-deftest prosody-dict-file-finds-vendored-copy ()
  (let ((prosody-cmudict-file nil))
    (should (equal (prosody-dict--file)
                   (expand-file-name "cmudict.dict" prosody-dict--directory)))))

(ert-deftest prosody-dict-file-missing-errors-noninteractively ()
  ;; In batch there is no one to ask, so a missing dict is an error
  ;; pointing at `prosody-dict-download'.
  (let ((prosody-cmudict-file nil)
        (prosody-dict--directory "/nonexistent/")
        (prosody-dict-download-file "/nonexistent/cmudict.dict"))
    (should noninteractive)
    (should-error (prosody-dict--file) :type 'user-error)))

;;;; Word rimes

(ert-deftest rhyme-perfect-rhyme-detected ()
  (should (cl-intersection (rhyme--word-rimes "see")
                           (rhyme--word-rimes "thee")
                           :test #'equal)))

(ert-deftest rhyme-slant-rhyme-not-detected ()
  ;; "love"/"move" is a historical rhyme, not a modern perfect rhyme.
  (should-not (cl-intersection (rhyme--word-rimes "love")
                               (rhyme--word-rimes "move")
                               :test #'equal)))

(ert-deftest rhyme-variant-pronunciations ()
  ;; "wind" (noun IH, archaic/verb AY) rhymes with both camps.
  (should (cl-intersection (rhyme--word-rimes "wind")
                           (rhyme--word-rimes "sinned")
                           :test #'equal))
  (should (cl-intersection (rhyme--word-rimes "wind")
                           (rhyme--word-rimes "find")
                           :test #'equal)))

(ert-deftest rhyme-spelling-fallback ()
  ;; Nonce words fall back to spelling rimes, marked with "~" so they
  ;; never match a dictionary rime; such matches count as eye rhymes.
  (let ((a (rhyme--word-rimes "brillig"))
        (b (rhyme--word-rimes "thrillig")))
    (should (equal a '("~ig")))
    (should (cl-intersection a b :test #'equal))))

;;;; Meter fitting

(ert-deftest scansion-vowelless-words ()
  ;; Letter names have syllables but no spelled vowel ("small-c").
  (should (equal (scansion--word-syllables "c") '((0) (1) mono)))
  (should (equal (scansion--word-syllables "tv") '((0 1) (1 1) poly)))
  (should (null (scansion--word-syllables "hmm"))))

(ert-deftest scansion-detects-iambic-meter ()
  (rhyme-test--with-poem "Shall I compare thee to a summer's day?
Thou art more lovely and more temperate:
Rough winds do shake the darling buds of May,
And summer's lease hath all too short a date:
"
    (should (equal (scansion--detect-meter (scansion--all-line-syllables))
                   '(0 1)))))

(ert-deftest scansion-meter-fit-promotes-and-clashes ()
  ;; "and this gives life to thee": the fit promotes the function
  ;; words "this" and "thee" into strong positions, and keeps the
  ;; spondee "gives life" as a substitution against the meter.
  (rhyme-test--with-poem "and this gives life to thee"
    (goto-char (point-min))
    (pcase-let ((`(,_cost ,feet ,marks)
                 (scansion--fit-line (scansion--line-syllables) '(0 1))))
      (should (= feet 3))
      (should (equal (mapcar (lambda (m) (nth 1 m)) marks)
                     '(0 1 1 1 0 1)))
      (should (equal (mapcar (lambda (m) (nth 2 m)) marks)
                     '(agree promoted clash agree agree promoted))))))

(ert-deftest scansion-describe-line-names-meter ()
  (rhyme-test--with-poem "So long as men can breathe, or eyes can see,"
    (goto-char (point-min))
    (should (equal (scansion-describe-line)
                   "10 syllables — iambic pentameter"))))

(ert-deftest scansion-no-meter-for-prose ()
  (rhyme-test--with-poem "The committee will reconvene on Thursday to
finalize the quarterly budget report and
review outstanding personnel matters before
the board meeting scheduled for next week.
"
    (should (null (scansion--detect-meter
                   (scansion--all-line-syllables))))))

;;;; Letters

(ert-deftest rhyme-letters ()
  (should (equal (rhyme--letter 0) "A"))
  (should (equal (rhyme--letter 25) "Z"))
  (should (equal (rhyme--letter 26) "AA")))

;;;; Grouping in a buffer

(defmacro rhyme-test--with-poem (text &rest body)
  (declare (indent 1))
  `(with-temp-buffer
     (text-mode)
     (insert ,text)
     ,@body))

(defun rhyme-test--groups ()
  (mapcar #'rhyme--ending-group
          (rhyme--assign-groups (rhyme--line-endings))))

(ert-deftest rhyme-quatrain-abab ()
  (rhyme-test--with-poem "The sun goes down beyond the day,
The moon comes up above the night,
And all the world has gone away,
And left behind a single light.
"
    (should (equal (rhyme-test--groups) '(0 1 0 1)))))

(ert-deftest rhyme-unrhymed-line-unmarked ()
  (rhyme-test--with-poem "A rose is blooming in the sun,
The winter wind is cold and gray,
The summer work is nearly done.
"
    (should (equal (rhyme-test--groups) '(0 nil 0)))))

(ert-deftest rhyme-blank-verse-shows-nothing ()
  (rhyme-test--with-poem "To be, or not to be, that is the question:
Whether 'tis nobler in the mind to suffer
The slings and arrows of outrageous fortune,
Or to take arms against a sea of troubles
"
    (should (cl-every #'null (rhyme-test--groups)))))

(ert-deftest rhyme-max-distance-bounds-links ()
  ;; Same rhyme nine verse lines apart: linked only if within distance.
  (let ((poem "The morning brought a golden day,
one,
two,
three,
four,
five,
six,
seven,
eight,
and then the light had gone away.
"))
    (rhyme-test--with-poem poem
      (let ((rhyme-max-distance 6))
        (should (null (car (rhyme-test--groups))))))
    (rhyme-test--with-poem poem
      (let ((rhyme-max-distance 9))
        (should (equal (car (rhyme-test--groups)) 0))))))

(ert-deftest rhyme-groups-chain-transitively ()
  ;; Terza rima: the b-rhymes of one tercet frame the next (aba bcb).
  ;; "come" has no perfect partner but shares its final consonant with
  ;; "dim", so it attaches to the b-group as a consonance rhyme.
  (rhyme-test--with-poem "I found myself within a forest dark,
And in the shadows heard a distant hymn,
A single voice as lonely as a lark.

The path ahead was overgrown and dim,
I could not see the way that I had come,
The light above the trees was growing slim.
"
    (should (equal (rhyme-test--groups) '(0 1 0 1 1 1)))
    (should (equal (mapcar #'rhyme--ending-kind
                           (rhyme--assign-groups (rhyme--line-endings)))
                   '(perfect perfect perfect perfect consonance perfect)))))

(ert-deftest rhyme-identical-refrain-links ()
  (rhyme-test--with-poem "Do not go gentle into that good night,
Old age should burn and rave at close of day;
Rage, rage against the dying of the light.

Though wise men at their end know dark is right,
Because their words had forked no lightning they
Do not go gentle into that good night.
"
    (should (equal (rhyme-test--groups) '(0 1 0 0 1 0)))))

;;;; Rhyme kinds

(defun rhyme-test--kinds ()
  (mapcar #'rhyme--ending-kind
          (rhyme--assign-groups (rhyme--line-endings))))

(ert-deftest rhyme-consonance-detected ()
  ;; The historical rhyme "love"/"prove" survives as consonance.
  (rhyme-test--with-poem "So are you to my thoughts as food to love,
Which I by lacking eyes could never prove.
"
    (should (equal (rhyme-test--groups) '(0 0)))
    (should (equal (rhyme-test--kinds) '(consonance consonance)))))

(ert-deftest rhyme-assonance-detected ()
  (rhyme-test--with-poem "The water shimmered on the lake,
The evening settled on the gate.
"
    (should (equal (rhyme-test--groups) '(0 0)))
    (should (equal (rhyme-test--kinds) '(assonance assonance)))))

(ert-deftest rhyme-eye-rhyme-detected ()
  ;; "cough"/"bough" share spelling but nothing phonetic.
  (rhyme-test--with-poem "The winter left him with a cough,
He shook the snow from every bough.
"
    (should (equal (rhyme-test--groups) '(0 0)))
    (should (equal (rhyme-test--kinds) '(eye eye)))))

(ert-deftest rhyme-perfect-beats-slant ()
  ;; A perfect partner wins even when a nearer slant match exists.
  (rhyme-test--with-poem "The sun goes down beyond the day,
The moon comes up above the night,
And all the world has gone away,
And left behind a single light.
"
    (should (equal (rhyme-test--kinds)
                   '(perfect perfect perfect perfect)))))

(ert-deftest rhyme-slant-respects-kinds-setting ()
  (rhyme-test--with-poem "So are you to my thoughts as food to love,
Which I by lacking eyes could never prove.
"
    (let ((rhyme-kinds '(perfect)))
      (should (equal (rhyme-test--groups) '(nil nil))))))

(ert-deftest rhyme-slant-skips-feminine-tails ()
  ;; "suffer"/"troubles" share only unstressed-tail vowels — too weak.
  (rhyme-test--with-poem "Whether 'tis nobler in the mind to suffer
Or to take arms against a sea of troubles
"
    (should (equal (rhyme-test--groups) '(nil nil)))))

;;;; Rendering and mode

(ert-deftest rhyme-overlays-and-letters ()
  (rhyme-test--with-poem "The sun goes down beyond the day,
The moon comes up above the night,
And all the world has gone away,
And left behind a single light.
"
    (rhyme-mode 1)
    (let ((ovs (seq-filter (lambda (o) (overlay-get o 'rhyme))
                           (overlays-in (point-min) (point-max)))))
      ;; 4 word highlights + 4 scheme letters.
      (should (= (length ovs) 8))
      (should (cl-some (lambda (o)
                         (equal (overlay-get o 'face) 'rhyme-1))
                       ovs)))
    (rhyme-mode -1)
    (should (cl-notany (lambda (o) (overlay-get o 'rhyme))
                       (overlays-in (point-min) (point-max))))))

(ert-deftest rhyme-describe-scheme ()
  (rhyme-test--with-poem "The sun goes down beyond the day,
The moon comes up above the night,
And all the world has gone away,
And left behind a single light.

Beside the lake, beneath the trees,
Fluttering and dancing in the breeze.
"
    (should (equal (rhyme-describe) "ABAB CC"))))

(ert-deftest prosody-mode-toggles-both ()
  (rhyme-test--with-poem "The sun goes down beyond the day,
And all the world has gone away.
"
    (prosody-mode 1)
    (should scansion-mode)
    (should rhyme-mode)
    (prosody-mode -1)
    (should-not scansion-mode)
    (should-not rhyme-mode)))

;;; rhyme-test.el ends here
