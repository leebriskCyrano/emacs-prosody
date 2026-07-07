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
(vowel groups with silent-e handling); syllable *counts* and stress
*values* come from cmudict: when spelling and dictionary disagree on
the count, the dictionary wins and the spelling analysis is stretched
(hiatus: "qui-et") or shrunk (silent letters: "state-ly") to fit.
Monosyllabic function words ("of", "can", "this", "thou", ...) are
shown as unstressed, since cmudict records citation-form stress.
Words with explicit accents ("belovèd") always sound the accented
vowel, and archaic contractions ("o'er", "'tis") are understood.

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

The mode enables only in `text-mode`-derived buffers (plain text,
Markdown, Org) — see `scansion-allowed-modes`.  In Markdown buffers,
headings, YAML front matter, and code blocks are left unmarked; other
modes can opt lines out via `scansion-skip-line-functions`.

## Commands

No keybindings are defined; bind these however you like (or just use `M-x`).

| Command                          | Purpose                                                        |
|----------------------------------|----------------------------------------------------------------|
| `scansion-mode`                  | Toggle the overlay display                                     |
| `scansion-toggle-at-point`       | Flip the syllable at point between ˘ and / (prefix arg clears) |
| `scansion-elide-at-point`        | Remove a syllable — "heav'n", "tow'rs" (prefix arg clears)     |
| `scansion-add-syllable-at-point` | Add a syllable on the vowel at point — "wingèd", "blessed"     |
| `scansion-set-word`              | Globally override a word's stress pattern (e.g. `01`)          |
| `scansion-describe-line`         | Guess the meter of the current line ("iambic pentameter")      |
| `scansion-refresh`               | Force a re-render                                              |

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

## Benchmark

The engine is scored against [For Better For
Verse](https://github.com/waynegraham/for_better_for_verse), UVA's
hand-annotated corpus of 87 poems (~1,200 lines) with expert
per-syllable scansion, including alternative readings:

```sh
bench/fetch.sh                        # download the corpus (once)
emacs -Q --batch -l bench/bench.el    # run the benchmark
```

Current results (v0.2):

| Metric                              | v0.1  | v0.2      |
|-------------------------------------|-------|-----------|
| Syllable-count accuracy (per line)  | 83.5% | **93.4%** |
| Stress accuracy (per syllable)      | 87.5% | **87.7%** |
| Always-iambic baseline (stress)     | —     | 74.2%     |
| Exact line match                    | 35.7% | 35.9%     |

The gold data records *metrical position* (function words are marked
stressed when promoted by the meter), while scansion.el reports
lexical stress — closing that gap needs a meter-aware layer, which is
the next milestone.

## Limitations

- Mark columns are display columns (tabs and wide characters align),
  but proportional fonts will not.
- Genuinely ambiguous syllable counts ("fire", "heaven", "towers")
  default to the dictionary's common pronunciation; adjust per
  instance with the elide/add-syllable commands.
- Stress shown is lexical: metrical promotion of function words
  ("and" in a strong position) is not yet inferred.
- Edits re-analyze only the changed lines; `scansion-refresh` rebuilds
  everything.
