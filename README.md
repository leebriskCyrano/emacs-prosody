# emacs-prosody

Emacs tooling for the prosody of verse: meter-aware scansion and
rhyme-scheme highlighting, driven by the [CMU Pronouncing
Dictionary](https://github.com/cmusphinx/cmudict).

- `scansion-mode` — the metrical reading of each line as an overlay
  line above it, fitted to the poem's meter
- `rhyme-mode` — rhyming line endings share a color, with the scheme
  letter after each line and the kind of rhyme distinguished
- `prosody-mode` — both together

Both displays are a **best fit, not an edited artifact**: the engine
infers a reading and shows its work; there are no per-syllable or
per-line override commands.

## scansion.el

```
 ˘  /   ˘   /   ˘    /      ˘  /     ˘   /
So long as men can breathe, or eyes can see,
```

Two layers:

**Lexical analysis.** Syllable *columns* are derived from spelling
(vowel groups with silent-e handling); syllable *counts* and stress
*values* come from cmudict: when spelling and dictionary disagree on
the count, the dictionary wins and the spelling analysis is stretched
(hiatus: "qui-et") or shrunk (silent letters: "state-ly") to fit.
Words with explicit accents ("belovèd") always sound the accented
vowel; archaic contractions ("o'er", "'tis") and vowel-less spoken
letters ("small-c") are understood.

**Meter fit.** The buffer's dominant foot is inferred (iamb, trochee,
anapest, or dactyl — see `scansion-meter`), and each line is fitted
to it by weighing the meter against the lexical evidence: function
words bend freely into strong or weak positions (shown in the
italic `scansion-promoted` / `scansion-demoted` faces), while
syllables whose stress genuinely resists the meter are kept and
flagged as substitutions (`scansion-substitution` face) — a trochaic
inversion or spondee stays visible as a deviation.  Prose and free
verse fit no foot well and fall back to plain lexical stress.
`scansion-describe-line` names the best fit ("iambic pentameter,
1 substitution").

## rhyme.el

```
I wandered lonely as a cloud                  A
That floats on high o'er vales and hills,     B
When all at once I saw a crowd,               A
A host, of golden daffodils;                  B
Beside the lake, beneath the trees,           C
Fluttering and dancing in the breeze.         C
```

Two line endings rhyme perfectly when they share a *rime* — the
phones from the last stressed vowel to the end of the word — within
`rhyme-max-distance` verse lines.  Groups chain transitively, so
terza rima and villanelle refrains connect.  Endings with no perfect
partner are then matched more loosely, and the display distinguishes
the kinds (see `rhyme-kinds`):

| Kind       | Example         | Word display    | Letter |
|------------|-----------------|-----------------|--------|
| perfect    | see / thee      | plain color     | `A`    |
| assonance  | lake / gate     | wavy underline  | `a`    |
| consonance | love / prove    | wavy underline  | `a`    |
| eye        | cough / bough   | underline       | `a`    |

Slant matching considers only masculine (one-syllable) rimes, so weak
polysyllabic-tail coincidences do not link.  Lines with no partner of
any kind stay unmarked — blank verse shows nothing.  Words with
several pronunciations ("wind") rhyme through any of them; words
missing from the dictionary fall back to spelling rimes.
`rhyme-describe` echoes the scheme ("ABAB CC", lowercase for slant,
`-` for unrhymed).

## Install

### MELPA (planned)

The intended recipe ships only the elisp; the dictionary is
downloaded on first use (see below):

```elisp
(prosody :fetcher github :repo "leebriskCyrano/emacs-prosody")
```

### Doom Emacs, from a local clone

In `packages.el`:

```elisp
(package! prosody
  :recipe (:local-repo "~/src/emacs-prosody" :files ("*.el" "cmudict.dict")))
```

No `config.el` entry is needed: the modes are autoloaded.  Then `doom
sync`, and `M-x prosody-mode` in any buffer of verse.

The modes enable only in `text-mode`-derived buffers (plain text,
Markdown, Org) — see `scansion-allowed-modes` / `rhyme-allowed-modes`.
In Markdown buffers, headings, YAML front matter, and code blocks are
skipped; other modes can opt lines out via
`scansion-skip-line-functions`.

## The dictionary

The CMU dictionary (3.5 MB) is found in this order:

1. an explicitly customized `prosody-cmudict-file`;
2. `cmudict.dict` or `cmudict.dict.gz` next to the library — the
   vendored copy, when installed from this repo (gzipped files are
   read transparently);
3. a previously downloaded copy at `prosody-dict-download-file`
   (`~/.emacs.d/prosody/cmudict.dict` by default).

If none exists — e.g. the package was distributed without the data
file (`:files ("*.el")`) — the first use asks permission and downloads
it with `prosody-dict-download`.  The URL is pinned to an upstream
commit and the download is verified against a SHA-256 checksum, then
installed atomically, so an interrupted or tampered transfer never
leaves a broken dictionary.  In batch sessions nothing is downloaded
without asking; run `M-x prosody-dict-download` instead.

## Commands

No keybindings are defined; bind these however you like (or just use `M-x`).

| Command                  | Purpose                                              |
|--------------------------|------------------------------------------------------|
| `prosody-mode`           | Toggle scansion and rhyme display together           |
| `scansion-mode`          | Toggle the scansion overlay display                  |
| `scansion-describe-line` | Name the meter of the current line                   |
| `scansion-refresh`       | Re-detect the meter and re-render                    |
| `rhyme-mode`             | Toggle the rhyme-scheme display                      |
| `rhyme-describe`         | Echo the detected scheme ("ABAB CDCD EFEF GG")       |
| `rhyme-refresh`          | Force a rhyme re-render                              |
| `prosody-dict-download`  | Fetch the CMU dictionary (checksum-verified)         |

## Customization

- `prosody-cmudict-file` — explicit path to the dictionary (default
  nil: find or download it, as above)
- `prosody-cmudict-url` / `prosody-cmudict-sha256` — pinned download
  source and its checksum
- `scansion-meter` — `auto` (infer the buffer's foot), nil (plain
  lexical stress), or an explicit foot like `(0 1)`
- `scansion-meter-threshold` — fit quality required to infer a meter
- `scansion-unstressed-mark` / `scansion-stressed-mark` /
  `scansion-secondary-mark` / `scansion-unknown-mark` — mark characters
  (defaults: `˘` `/` `\` `x`)
- `scansion-function-words` — monosyllables the meter may bend freely
- `scansion-guess-unknown` — guess stress for out-of-dictionary words
  instead of marking them `x` (default `t`)
- `scansion-idle-delay` / `rhyme-idle-delay` — seconds of idle time
  before re-rendering after an edit
- `rhyme-kinds` — which rhyme kinds to detect (default: all)
- `rhyme-max-distance` — how far apart directly linked endings may be
  (default 6 verse lines)
- `rhyme-show-letters` — show A/B/C letters after rhyming lines (default `t`)
- Faces: `scansion-stressed`, `scansion-unstressed`, `scansion-unknown`,
  `scansion-promoted`, `scansion-demoted`, `scansion-substitution`;
  `rhyme-1` ... `rhyme-8` (groups cycle through them), `rhyme-slant`,
  `rhyme-eye`

## Benchmarks

**Scansion** is scored against [For Better For
Verse](https://github.com/waynegraham/for_better_for_verse), UVA's
hand-annotated corpus of 87 poems (~1,200 lines) with expert
per-syllable scansion, including alternative readings.  The gold data
records *metrical position* (function words marked stressed when the
meter promotes them), which is exactly what the meter fit produces:

```sh
bench/fetch.sh                        # download the corpus (once)
emacs -Q --batch -l bench/bench.el    # run the benchmark
```

| Metric                             | v0.1  | v0.2  | v0.4 lexical | v0.4 fitted |
|------------------------------------|-------|-------|--------------|-------------|
| Syllable-count accuracy (per line) | 83.5% | 93.4% | 93.5%        | 93.5%       |
| Stress accuracy (per syllable)     | 87.5% | 87.7% | 87.7%        | **89.6%**   |
| Always-iambic baseline (stress)    | —     | 74.2% | 74.3%        | 74.3%       |
| Exact line match                   | 35.7% | 35.9% | 35.8%        | **43.6%**   |

**Rhyme detection** is scored against the [Chicago Rhyming Poetry
Corpus](https://github.com/sravanareddy/rhymedata) (Reddy &
Sonderegger), ~11,500 stanzas of public-domain English poetry with
gold rhyme schemes; pairs of lines are scored on whether they are
grouped together:

```sh
bench/fetch-rhyme.sh                        # download the corpus (once)
emacs -Q --batch -l bench/rhyme-bench.el    # run the benchmark
```

| Detection             | Precision | Recall | F1        | Exact scheme |
|-----------------------|-----------|--------|-----------|--------------|
| perfect rhymes only   | 95.7%     | 68.6%  | 79.9%     | 36.4%        |
| + slant and eye (default) | 88.8% | 89.1%  | **89.0%** | **63.3%**    |

Much of the corpus is historical verse, so pronunciation drift
("prove"/"love") makes slant detection do real work: it recovers
twenty points of recall for seven of precision.

## Tests

```sh
emacs -Q --batch -L . -l test/rhyme-test.el -f ert-run-tests-batch-and-exit
```

## Limitations

- Mark columns are display columns (tabs and wide characters align),
  but proportional fonts will not.
- The analysis is not editable by design — genuinely ambiguous
  readings ("fire" as one syllable or two) resolve to the best fit,
  which may not be your reading.
- The meter fit assumes one dominant foot per buffer; poems that
  switch meters mid-way get the majority meter throughout.
- Scheme letters run continuously through the buffer rather than
  restarting per stanza, so a long ballad accumulates letters (AA,
  AB, ... after Z).
- Scansion edits re-analyze only the changed lines (meter re-detection
  waits for `scansion-idle-delay`); rhyme recomputes the whole buffer
  after `rhyme-idle-delay` — both stay cheap because only line
  analysis is repeated.

## License

GPL-3.0-or-later — see [LICENSE](LICENSE).

The vendored `cmudict.dict` is the [CMU Pronouncing
Dictionary](https://github.com/cmusphinx/cmudict), copyright Carnegie
Mellon University, under the BSD-2-Clause license.  It is not part of
the MELPA package, which downloads it (with consent, checksum-verified)
on first use.
