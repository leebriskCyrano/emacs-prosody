# scansion.el

An Emacs minor mode that displays the metrical scansion of verse as an
overlay line above each line of text:

```
 ˘  /   ˘   /   ˘    /      ˘  /     ˘   /
So long as men can breathe, or eyes can see,
 ˘  /    /      ˘   ˘     ˘   /     /    ˘   ˘
So long lives this, and this gives life to thee.
```

Stress data comes from the [CMU Pronouncing
Dictionary](https://github.com/cmusphinx/cmudict) (`cmudict.dict`,
vendored in this repo). Syllable *columns* are derived from spelling
(vowel groups with silent-e handling); stress *values* come from
cmudict, preferring the pronunciation variant whose syllable count
matches the spelling analysis. Monosyllabic function words ("of",
"can", "this", "thou", ...) are shown as unstressed, since cmudict
records citation-form stress.

## Install (Doom Emacs)

In `packages.el`:

```elisp
(package! scansion
  :recipe (:local-repo "~/src/emacs-prosody" :files ("scansion.el" "cmudict.dict")))
```

In `config.el`:

```elisp
(use-package! scansion
  :commands (scansion-mode))
```

Then `doom sync`, and `M-x scansion-mode` in any buffer of verse.

## Commands

No keybindings are defined; bind these however you like (or just use `M-x`).

| Command                    | Purpose                                                        |
|----------------------------|----------------------------------------------------------------|
| `scansion-mode`            | Toggle the overlay display                                     |
| `scansion-toggle-at-point` | Flip the syllable at point between ˘ and / (prefix arg clears) |
| `scansion-set-word`        | Globally override a word's stress pattern (e.g. `01`)          |
| `scansion-describe-line`   | Guess the meter of the current line ("iambic pentameter")      |
| `scansion-refresh`         | Force a re-render                                              |

Since scansion is inherently ambiguous — "this" can occupy a strong or
weak position depending on context — `scansion-toggle-at-point` records
a buffer-local, position-anchored override. `scansion-set-word`
overrides a word everywhere; persist those with
`(customize-save-variable 'scansion-stress-overrides ...)`.

## Customization

- `scansion-unstressed-mark` / `scansion-stressed-mark` /
  `scansion-secondary-mark` / `scansion-unknown-mark` — mark characters
  (defaults: `˘` `/` `\` `x`)
- `scansion-function-words` — monosyllables rendered unstressed by default
- `scansion-guess-unknown` — guess stress for out-of-dictionary words
  instead of marking them `x` (default `t`)
- `scansion-idle-delay` — seconds of idle time before re-rendering after
  an edit
- Faces: `scansion-stressed`, `scansion-unstressed`, `scansion-unknown`

## Limitations

- Mark alignment assumes plain monospaced text without tabs.
- Spelling-based syllabification is heuristic; words like "fire" or
  "player" (where spelling and pronunciation disagree on syllable
  count) may place or count marks imperfectly.
- The whole buffer is re-analyzed on refresh — fine for poems, not
  meant for huge files.
