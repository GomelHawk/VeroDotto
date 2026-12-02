# VeroDotto - working notes

Context for continuing work on this repository. The current version is whatever
`plugins/vero-dotto/.claude-plugin/plugin.json` says; no other file states one. The
plugin's name is always written **VeroDotto** (display) or `vero-dotto` (key); the slogan
is *Read true. Spend less.*

## Working rules

- **A question gets an answer, nothing else.** When the owner asks for information -
  "how does X work", "what about Y", "why is Z" - reply with the information and change
  no files. Do not edit, stage, create or delete anything as a side effect of answering.
- **Ask before changing anything that was not asked for.** If you spot something worth
  changing - wrong documentation, a bug, a stale reference, an obvious improvement - say
  what it is and why it should change, then wait for a yes. Noticing a problem while
  doing something else is a reason to report it, not a licence to fix it. Approval for
  one change never extends to the next thing you notice.
- **Never commit.** Do not run `git commit`, `git push`, `git tag`, `git rebase` or
  anything else that writes history - not even when the work is finished, the tree is
  clean and the change is obviously correct. Editing files and staging them is fine;
  creating a commit is the repo owner's call, always.
- **Finish with a really short commit description.** When an implementation is done, hand
  back a one-line commit message for the owner to use. One line, no body, no explanation
  wrapped around it.
- **Documentation describes the plugin as it is, not its history.** No "was decided",
  "replaced", "earlier design" or similar in any published file; a section that moves a
  user from an older release is the one exception.

## What this is

A Claude Code plugin - a **mod**: one TypeScript hooks module, like VeroDiff 1.x - that
lets Claude read documents it otherwise cannot read well (Word, Excel, PowerPoint, PDF,
OpenDocument, HTML, EPUB, e-mail) as clean markdown, automatically, with fewer tokens. A
mention, a path written in the prompt or the model's own Read is converted once, cached
by content in `~/.cache/verodotto`, handed to the model as markdown, and the saving is
shown in a band above the prompt. *Read true. Spend less.*

Repository `GomelHawk/VeroDotto`, plugin `vero-dotto`, display name `VeroDotto`, command
`/vero-dotto`, MIT. English only, by the owner's decision. Installed only from
[VeroPlugins](https://github.com/GomelHawk/VeroPlugins) (marketplace `vero-plugins`), the
one catalog for every Vero plugin; that repository's CLAUDE.md has the catalog rules and
the canonical source check, and its STANDARD.md the rules every Vero plugin follows.

## Repository layout

```
VeroDotto/                                  the plugin's repository (no catalog: VeroPlugins is the marketplace)
├── .gitattributes                          forces LF (scripts are bash); fixtures are bytes
├── .github/workflows/ci.yml                manifests + tests, shell, python, smoke, convert, endings
├── .github/workflows/release.yml           a v* tag tells VeroPlugins' CI to re-check the entry
├── .github/dependabot.yml                  github-actions only (Python pins are in convert.py)
├── assets/                                 logo.png, horizontal-logo.png
├── tests/smoke.sh                          verodotto.sh's suite: bash + coreutils, a fake uv
├── tests/convert.sh                        real conversions of every fixture (network once)
├── tests/fixtures/                         one tiny file per format + .expect / .reject
├── tests/make-fixtures.py                  regenerates the fixtures; run by hand, output committed
├── install.sh                              validate -> VeroPlugins marketplace add -> plugin install (--scope)
├── uninstall.sh                            plugin uninstall (+ --scope, --purge)
├── CLAUDE.md                               this file
├── CONTRIBUTING.md                         testing, CI, publishing
├── README.md                               user docs (byte-identical copy in the plugin)
└── plugins/vero-dotto/
    ├── .claude-plugin/plugin.json          name, version, userConfig, "types"
    ├── hooks/hooks.json                    { "modules": ["./register.tsx"] } and nothing else
    ├── hooks/register.tsx                  the mod: hooks, band, command
    ├── hooks/rules.ts                      pure: formats, decisions, estimates, band text, paths
    ├── hooks/source-check.ts               the source check, byte-identical to VeroPlugins/shared/hooks
    ├── types/index.d.ts                    PluginState['vero-dotto']
    ├── scripts/verodotto.sh                where / status / setup / convert / save / sibling / sizes / clean / purge
    ├── scripts/convert.py                  PEP 723 script: the converters
    ├── tests/rules.test.ts                 claude plugin test: rules.ts
    ├── tests/hooks.test.ts                 claude plugin test: every hook, both surfaces
    ├── tests/source-check.test.ts          claude plugin test: the source check's table (VeroPlugins/shared/tests)
    ├── CHANGELOG.md
    ├── LICENSE
    └── README.md
```

## How it works

**`verodotto.sh`** is the one shell entry point and the only place that knows the cache
layout; the module asks it (`where`), never recomputes. Cache:
`${VERODOTTO_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/verodotto}`, where a `VERODOTTO_DIR` or
`XDG_CACHE_HOME` that is relative, holds `.`/`..`, or lies inside the project the script
runs in (its working directory, or the repository holding it - the nearest folder upwards
with a `.git` entry, `work_tree()`, found without running git - all resolved with
`pwd -P`) is passed over with a line on stderr (`is_usable_cache()`): a repository's
settings must not point the cache at files it ships. An unset or empty `HOME` ends the
script with a message and exit 1, never an empty cache name. Inside: `bin/uv` (absent when a
system uv ≥ 0.5 is used), `python/` and `uv-cache/` (uv's own, private), `ready` (setup
marker, one-line JSON), `setup.lock/` (only while setting up; stale after 15 min),
`docs/<key>/{doc.md,meta.json,source.sha}` (plus `images/image-001.png` … for a conversion with
its pictures; `source.sha` the checksum of the file it was made from, added to a cached
conversion that lacks it when it is asked for again), `docs/.lock-<key>/` (only while a finished conversion is moved in: two
conversions of one file at once take turns, and the second keeps the first's folder),
`index.tsv` (key, last used, reads, tokens saved; read, changed and renamed under
`tsv.lock/`, so parallel runs lose no count; `saves.tsv` gets one appended row per save,
the last row of a copy counting), `save-<hash>.lock/`
(only while a copy is saved: one per real folder and copy name),
`memo.tsv` (path+size+mtime → sha, so an unchanged file is not re-hashed). A path holding a
line break or a tab is never written to a `.tsv` (`is_row_safe()`): such a file is hashed
every time, and a copy at such a path is not saved. `DIR` has one spelling: on Git Bash it
is turned into `cygpath -u`'s, so a `VERODOTTO_DIR` or `XDG_CACHE_HOME` in Windows spelling
compares like every path the script takes in.
Every uv call goes through `run_uv()`: private `UV_CACHE_DIR` and `UV_PYTHON_INSTALL_DIR`,
`UV_PYTHON_PREFERENCE=only-managed`, `UV_NO_CONFIG=1`, `UV_PYTHON_INSTALL_BIN=0` (no link
in `~/.local/bin`), `UV_PYTHON_INSTALL_REGISTRY=0` (no Windows registry entry), and
`VIRTUAL_ENV`, `PYTHONPATH`, `PYTHONHOME` unset. Conversions run `--offline`.
`tests/convert.sh` runs everything with an empty `HOME` and fails if anything lands in it.

**Setup** (`setup`): lock by `mkdir`; uv from PATH, else the pinned release
(`UV_VERSION`, per-target SHA-256 in the script, never the `.sha256` next to the
download); `uv run --python 3.12 --script convert.py --selftest` installs the PEP 723
dependencies and converts one built-in sample per converter; then `ready` records the
dependency header's hash, uv's version and source, and the converters' versions.
`status` says `ready` only while that hash and (for our own uv) its version match - a
release that changes the pins sets up again, downloading only what changed.

**The module's setup flow**: `session.start` awaits `status` (one quick call); ready →
`view.ready = 'yes'`. Otherwise, with `autoSetup` and past the back-off (1 h, 6 h, 24 h,
`$.store` `setupFailures`/`setupFailedAt`), it starts `setup` in the background
(`setup()`, never awaited): a toast before the first download (`noticeShown`),
a toast with the outcome. Setup runs through `$.process.spawn`, so each `step: N/3 ...`
line the script writes to stderr lands in `view.setupStep` as it comes, and a
`$.clock.every(1000)` tick keeps `view.setupElapsed`; the band draws them as a row. A
failure leaves a row with the reason, **Retry** and **×** (`isSetupNoteHidden`); a
failure remembered from an earlier session (the back-off) draws none. `autoSetup` off →
`ready = 'off'`, only `/vero-dotto setup` downloads. Another session holding the lock
reads as `preparing` (row: "another Claude Code session is running it"); `turn.start`
re-checks.

**Closed mid-setup**: the spawned child dies with the session or module; the script's
trap removes the lock, and a lock left by a hard kill names a pid that is gone, so
`lock_is_fresh()` counts it stale at once (age only for a lock with no pid). `ready` is
written last, so a half setup is never ready; uv's cache keeps finished downloads, and a
rerun took 26 s instead of ~100 s (measured).

**Conversion** (`convert FILE [--images]`): key = sha256(file sha | convert.py's own hash |
the three size options, plus `|images` for the variant with pictures), so a converter
change or another option converts again, and the two variants never share a folder. Output line 1 is
`<folder>TAB cached|new`, then `meta.json`. `convert.py` is a **lean stack** by the
owner's decision (~240 MB with uv and Python, against ~600 MB with markitdown + pandoc +
pandas): mammoth + markdownify for docx, python-pptx, openpyxl / xlrd / odfpy for sheets
(streamed: sized first, summarised past the limits), its own odfpy walker for odt and odp,
striprtf, pdfplumber for PDF (kept for its table detection, +10 MB: tables become markdown
tables in reading order), markdownify for html and epub (spine order), olefile for msg,
Python `email` for eml. It counts what markdown loses (images, charts, embedded objects,
formulas, attachments, summary rows), estimates tokens, and flags `keep: little-text` (PDF
under 200 chars a page, picture links not counted), `empty`, or `too-large-unpacked`: a
zip-based document (docx, xlsx, pptx, odt/ods/odp, epub) whose central directory declares
over `MAX_UNPACKED_BYTES` (1 GB) in all is not converted - nothing is read from its members,
the band says `skipped: too large when unpacked`. A file that is no zip converts (or fails)
as always. A watchdog thread ends it past `--timeout`.

**Pictures** (`--images`, `Pictures` in convert.py): the script passes convert.py the
*final* folder's `images` path (the links name it; the conversion is written in
`docs/.tmp-*` and moved). Each picture's kind is sniffed from its first bytes - png, jpg,
gif, webp; anything else is left out - and written once (same bytes, one file) as
`image-NNN.<kind>`, a name the converter makes, never one from the document. Caps: 200
pictures, 10 MB each (a zip's declared size checked first, members read in 64 KB chunks),
50 MB a document; once the count or the total is reached (by the declared size where
there is one), further pictures are left out without being read. Each place in the text gets a random token, turned into
`![alt](<path>)` at the end (alt: control characters → spaces, `[ ]` → `( )`, at most 200
characters); what was left out is one `lost` entry and one sentence at the end of the
markdown, and the zip's `N images` count is dropped. Per format: docx in place (mammoth,
`external_file_access=False`: a linked picture is never opened), pptx per slide, odt in
place (pictures the walk does not reach, in a table say, in a `## Pictures` list at the
end), odp per slide without its notes, epub in place (`src` resolved inside the zip only;
remote, `data:` and `..` past the root stay out), xlsx a `## Pictures` list from
`xl/media`, pdf per page, `DCTDecode` streams only (JPEG as stored; others would need
decoding). html, eml, msg, rtf, xls, ods: none. Without `--images` the markdown is
exactly as before and `meta.pictures` only counts the pictures that could be linked; with
it, `meta.images` lists the files. The counting runs without `--images` too, so every
place that touches pictures catches its own failure (`Pictures.failed()`): it costs
that picture - left out, with pictures linked - never the conversion. Nothing is
fetched from the network.

**Decisions** (`rules.ts`): `classify()` → convert / keep / doc; `decide()` → serve, or
keep for `little-text`, `empty`, or a saving under `minSavingPercent` (a summary is always
served). Estimates: characters ÷ 4, ÷ 3 when over 30% of letters are non-Latin; original =
PDF pages × 1,600 + text, Office/ODF raw XML text (a floor), HTML/RTF/eml raw text.

**Flows** (all in `register.tsx`, every hook but the three lifecycle hooks with a
`.catch` that falls back to `next(e)`, so failure is never worse than no plugin; the
read path's refuse or ask instead, below, and the command's answers `TOAST.error`):

- **Siblings**: a `<path>.md` that is a symbolic link is no sibling (`isLink`). `siblingOf()` asks `verodotto.sh sibling` first - a copy VeroDotto saved
  is in `saves.tsv` with the checksum of the original its conversion was made from, so
  fresh/stale is by content; a
  copy written by hand is `unknown` and file dates decide. A fresh copy is read. A stale
  one is passed over: the original is converted and that conversion is read in the same
  request (`staleCopy` on the outcome, `hasStaleCopy` on the band item, the context names
  the copy), served even under `minSavingPercent`; the copy itself is never written
  without Yes. Only when no conversion can be made (not ready, too large, failed) is the
  stale copy read, with a context that tells the model not to convert by hand. Decided
  with the owner: the earlier "Update from original" button came after the model had
  already read the old copy, which made it useless for that request.
- **The original is judged first, on every route.** On the model's Read the engine's own
  gates do it (see the two routes below); elsewhere `outcomeOf()` asks `$.tool.check` for
  a Read of the original (or takes the verdict its caller has) and passes a denied one on
  untouched: nothing converted, no copy next to it read in its place, no row, no count. `/vero-dotto show` and `save`, and the row's
  Save, act only for an original that is `allow`ed; a denied one gets `deniedText()`, one
  that would ask `asksText()`. `convertOutcome()` records nothing: it returns the
  conversion with where its `doc.md` and exactly its picture paths (`picturePaths()`,
  generated names only) really are (`mdReal`, `pictureReals`), each only after
  `servable()` finds a regular file, no link, whose real path is exactly the real `docs/`
  folder plus its name there (`docsOf()`: `where` asked once, `docs/` resolved); a
  `doc.md` that fails is not served (`kept`, `failed`), a picture that fails is left out.
  **`recordServed()` is the one place a conversion is recorded**, in the module-level
  `redirects` (keyed by where each file really is, with the original and its kind `doc` or
  `picture`), and only where a Read of the original was really delivered through the
  gates: the `call` route's rewritten call came back with no deny and no error, the `run`
  route's own nested Read succeeded, a mention's `next` came back with no deny. A
  conversion made earlier - a path written in the prompt (`pending`), `show`, `images` -
  records nothing until the Read that uses it has passed. `siblingOf()` records a markdown
  copy (`copy`, by its own spelling and its real path): a copy is judged by its original's
  verdict and then the engine's, never looser than the engine. A Read of the original
  that comes back refused - a deny, an error, a question nobody answered, on the `call`
  route after the rewrite or on the `run` route before `tool.run` - marks it refused
  (`markRefused()`): the conversion made for it and every one recorded for it go into
  `refused`, and each is denied (`refusedReason()`) until a Read of the original is
  delivered again, which lifts the mark. Both maps hold at most `MAX_REDIRECTS`, oldest out
  first (`remember()`), emptied at `session.end`.
- **Pictures**: `convertOutcome()` converts with `--images` when the format has them and the
  `images` option is on (the default) or the person asked for this file (`withImages`), so
  by default a picture format's conversion is the `|images` cache variant; formats without
  pictures convert as always. The row's **+ images** (`withPictures()`: one converted file, `pictures > 0`, a format
  that has them, the option off) and `/vero-dotto images <file>` share `addPictures()`:
  paused → refused; a press while its conversion runs (`picturing`) → ignored; verdict
  (deny refuses); then `withImages` and the one path every read takes (`outcomeOf()`),
  so the size limit, readiness and a markdown copy next to it (Claude reads the copy;
  no pictures are added) each refuse in one line; then the row item replaced (`linked`,
  `· N pictures linked`), `toldAbout` dropped, and `imageNotes` queues
  `picturesContext()` for the person's next prompt (`prompt.submit`; never `asUser`,
  never a prompt of its own).
  **Save** copies the conversion the row holds (`docDir`; `/vero-dotto save` converts
  with `--images` where a read would) to `<original>.md`, and its pictures - regular files
  named `image-NNN.<kind>` in its `images/`, never a link - into `<original>.images/`
  beside it. Whoever can write in the original's folder can swap any name in it while Save
  runs, so `verodotto.sh save` writes nothing by a path. It takes the conversion folder and
  the copy's path only in full (an empty or relative one is refused), enters the copy's
  folder once in its own process (`cd -P`, `CDPATH` unset) and from then on uses single
  names relative to that real folder; a real folder whose path holds a line break or tab
  answers `refused: name`. One save of a copy at a time: `lock_take()` makes
  `save-<hash>.lock/` in the cache (the hash of the real folder and the copy's name, the
  save's pid inside; one whose pid is gone is taken over, `lock_is_dead()`: the pid read twice, so a lock handed on meanwhile is left alone), and a second
  save of it meanwhile answers `busy` - `save()` says `another save of it is still
  running`. There the original must be a regular file, no link, whose checksum is the
  conversion's `source.sha` (hashed every time, no memo). `orig_sha()` opens it once, in a
  child: `exec 4<`, then `[ -f /dev/fd/4 ]`, and the descriptor's device and inode
  (`node_of -L /dev/fd/4`) must be those of the name itself (`node_of`, no `-L`) - so a link
  swapped in at any moment is refused, never hashed - and only then the descriptor is
  hashed into `sha.<pid>` in the save's lock folder. A watcher kills that child after
  `HASH_STEPS` (30 s), when the save is stopped, or - the save killed outright - on its
  own, so a FIFO swapped in answers instead of hanging. One that is gone, a link, a FIFO
  or a device answers `refused: original`, other bytes or a conversion with no
  `source.sha` `stale`, and `save()` converts again once and saves that one (a second
  `stale` is a failure). What exists is decided under the lock (`save_state()`), and
  decided again right before the first write. Each file is created under a fresh temporary name (`save_tmpname()`: `.vd-save.` and 12 random hex
  digits from `/dev/urandom`, `$RANDOM` without it), exclusively - `set -o noclobber` +
  `exec 3>`, after `open_tmp()` passes over any name that exists, because noclobber opens
  an existing FIFO, device or link to one without O_EXCL; the name is held (`SAVE_TMP`)
  from before the open - written through that descriptor (`cat`, `relink()`) with the
  caller's umask (no chmod by name), and renamed onto its name by `place()`: GNU `mv -T`
  (Linux, Git Bash) or BSD `mv -h` (macOS), since a plain `mv` moves into the folder a link
  at the name points to. A folder at the name is looked for right before each rename, and
  after it `placed()` checks the name is a regular file, no link, with the device and inode
  the descriptor had: anything else - a temporary name swapped for a link or another file,
  a folder planted at the name in between (BSD `mv -h` then moves the temporary file into
  it, where it stays: the save never reaches below the folder) - answers `failed`, and no
  row is written. Pictures first, by a child process (`save_pictures()`) the save waits
  for: `<original>.images` is made only after the original is checked (a caller's umask
  that masks any of the owner's bits answers `refused: umask`, only when that folder is to
  be made), entered the same way and taken only when `pwd -P` is the copy's folder's real
  path plus its name (both taken by `capture()`, which keeps a trailing line break); the
  copy last. A copy's name that is a link, a FIFO or a folder refuses before anything is
  written, a hard link is replaced; a `.images` that is a link
  or no folder refuses, a folder at a picture's name refuses, a link there is replaced.
  Nothing else in either folder is written, moved or deleted. A save that fails after some
  pictures were placed answers `failed` and keeps them; pictures of an earlier save beyond
  the new set are left as they are, as is everything else. INT, TERM and HUP only set
  `STOPPED`; the save ends at its next step - after the command running then (one
  picture's `cat`, `relink()`'s `awk`) - with `failed`: the child is sent TERM and waited
  for, and each process removes the temporary name it holds from the folder it was made in
  (`drop_tmp()`, `save_exit()` also gives the lock back). Once the copy is in place the
  answer is `saved` whatever arrives. The child checks before each picture that the save
  still runs (`kill -0 $$`), so a save killed outright (SIGKILL) leaves its child to finish
  at most the picture it is writing. Such a save can leave one regular file per folder,
  which a later save removes (`sweep_tmp()`: regular files of this user, no link, exactly
  the generated pattern, older than `SWEEP_MIN` 10 minutes, no recursion), and its lock,
  which the next save of that copy takes over (one killed between its `mkdir` and the
  pid's write leaves a lock without a pid: `lock_take()` takes it over once nothing has
  touched it for over a minute, `lock_is_bare()` - by age, never by how often it was
  seen without one, because every lock is without its pid for a moment when taken and
  when given back).
  INT, TERM and HUP are caught from the script's first line for `save`. When the script
  says nothing (killed, timed out) `save()` says `stopped before it finished`.
  Every link to a copied picture (`](<prefix>/name)` or `](<<prefix>/name>)`, the prefix
  spelt as convert wrote it, `native_path`) is rewritten by literal matching in awk
  (`relink()`: each line split once at every `](` and each part looked at once, so a line
  costs time in proportion to its length; a prefix holding `](` itself spans that many more
  parts) to `](<<original name>.images/name>)`: a saved copy never points into the
  cache, which is pruned. It answers `saved N`. What exists answers `exists md`,
  `exists images` or `exists both` before anything is written, and the band's question and
  `/vero-dotto save`'s answer name just that. The band's Yes passes what it asked about
  (`--force md|images|both`, `confirmingSaveOf`); more found there by then answers
  `exists` again and the band asks again; `/vero-dotto save <file> --force` is plain
  `--force`, everything (`saveCommand()` takes the path as typed and takes off only a
  `--force` before or after it). Overwriting replaces the pictures of the same names and never
  deletes anything in the folder. A conversion folder whose key holds `/` or starts with
  `.` is no conversion. `saves.tsv` records the checksum the saved conversion was made
  from. An original whose name holds `<`, `>`, `\`, `&`, `#`, `?`, `%` (a renderer reads
  them as a URL's escape, query or fragment), a space at either end, bytes that are no
  UTF-8 (`iconv` must give the name back unchanged - musl's and BusyBox's drop invalid
  bytes and succeed; without iconv, any byte outside printable ASCII) or a character not shown as
  its bytes are (`has_hidden()`, matched as bytes under `LC_ALL=C` in text already valid
  UTF-8, where each character has one spelling: controls U+0000-U+001F, U+007F,
  U+0080-U+009F; U+061C; U+200B-U+200F; U+2028-U+202E; U+2060-U+2064; U+2066-U+2069;
  U+FEFF; tags U+E0000-U+E007F) answers
  `refused: name`, and `save()` saves the plain conversion instead; a copy's path with a
  line break or tab answers `refused: name` for the plain one too. `save()` runs with the
  conversion's timeout, not the quick one. The saved pictures are ordinary files of the
  project: a Read rule written for the original does not cover `<original>.images/`.
- `outcomeOf()` order: classify → the original's verdict (deny → as is) → sibling
  `<path>.md` wins → over `maxFileMb` (stat) → kept as `too-large`, one toast per file per
  session (`skipNotified`) → not ready → as is → convert → decide.
- `prompt.mention` → `outcomeOf()`: denied → passed on untouched (the engine raises no
  mention for a path a deny rule covers, so this only backs it up); sibling `<path>.md`
  wins; not ready → as is; convert → decide → `next({ ...e, path: doc.md })` + context
  naming the original and the losses; `recordServed()` once `next` came back with no
  deny. Band item recorded; stats counted. A mention is
  judged by the deny rules only, where it lands, and never asks, so an original that
  would ask is rewritten like one that is allowed: no question is skipped.
- **The model's Read: two routes** (`readRoute()`). Claude Code's Read refuses a binary
  extension in its own input check (`validateInput`), which runs before the PreToolUse
  hooks, `tool.check` and `tool.run`; `READ_REFUSED` lists the converted formats it refuses
  (docx xlsx xls pptx odt ods odp epub, and doc). Each call is tracked by its `tool_use_id`
  (the same at every event of one call) in `serving` (`Serving`: route, original, outcome,
  the rewritten path, a PreToolUse question), at most `MAX_SERVING`, taken out in the
  `tool.call` hook's `finally`, emptied at `session.end`.
  - **`run`** - pdf (not by `pages`), rtf, html, htm, eml, msg. `tool.call` passes the call
    on unchanged, so every gate judges the Read of the original: deny rules (in Read's input
    check), PreToolUse hooks, other plugins, the mode, the dialog naming the original. Only
    once it is allowed, `tool.run {Read}` makes the outcome (`readOutcome(…, 'allow')`: the
    prompt's `pending` job, else `outcomeOf()`) and, for `served`/`sibling`, answers with
    `{ result }` of VeroDotto's own `$.tool.call({ tool: 'Read', file_path: doc.md | copy,
    offset, limit, allow_large })` - Read's own numbering, caps and "unchanged" - and
    `recordServed()`. That Read is bound by no rule (see the gotcha), so before it the
    hook asks `rulesDeny()` - a `$.tool.check` query of the path about to be read, which
    the `tool.check` hook passes straight beneath it (`probing`: VeroDotto's own query, no
    `tool_use_id`), so the answer is the engine's own with the person's deny rules - and
    checks a `doc.md` with `servable()` again. A deny there, a failed check, the nested
    Read's deny or error, a kept outcome or a failure → `next(e)`, the plain Read of the
    original. The `tool.call` hook reports after `next` from `serving`
    (`reportRead()`: band, counts, context once per file). A denied or unanswered call
    never reaches `tool.run`, so nothing is converted for it; the `tool.call` hook then
    marks the original refused, with what a prompt converted ahead for it
    (`readOutcome(…, 'deny')`).
  - **`call`** - the `READ_REFUSED` formats. The `tool.call` hook asks `$.tool.check` for
    the original (a deny stands, nothing converted, the original marked refused), skips
    the rewrite where the organization's PreToolUse hooks may run for Read
    (`isOrgGated()`, the one gate for this and for `prompt.submit`: `hasOrgReadHook()`
    reads `$.settings.read({ source: 'policy' })` and `hasReadHook()` parses its matchers
    as the engine does - a matcher of `[a-zA-Z0-9_|, -]` only is a list of names split at
    `|` or `,` and trimmed, anything else a regular expression, compared without case, a
    doubt counting as a match; a refused read counts as such a hook; kept as `org-hooks`,
    the row says why), else converts (`readOutcome()`) and rewrites `file_path` to `doc.md`
    (or the copy), tracking the call in `serving` (with `handed` and its real path) and its
    id in `rewriting`. After `next`: a deny or an error → `markRefused()`, else
    `recordServed()`. `classic.PreToolUse {Read}` hands the hooks beneath it the ORIGINAL
    (`next({ ...e, file_path: original })`): their deny refuses with their reason; their
    `ask` is recorded (`hookAsk`); the `updatedInput` the re-pointing produces is dropped,
    a different one (`isOtherInput()`) is a deny (`changedInputReason()`); its `.catch`
    denies (`unhookedReason()`). A call in `rewriting` whose `serving` entry is gone (a
    `/clear` mid-call, or past `MAX_SERVING` in flight) is denied there
    (`untrackedReason()`), never passed on by its cache path; `rewriting` is not capped and
    not emptied by `/clear` - each id leaves in its own call's `finally`. VeroDotto's own
    nested Read on the `run` route has an id of its own, never in `rewriting`.
- **`tool.check {Read}`** (every Read's decision): `judgeRead()` gathers the facts -
  who reads (`rewritten`: the `call` route's call, matched by its `serving` entry and the
  handed path or its real path; `handover`: VeroDotto's own nested Read,
  `next.origin.plugin === PLUGIN` with a `tool_use_id`, of exactly what an in-flight `run`
  route call hands over, a `doc.md` only while still `servable()`; `own`: any other Read
  of VeroDotto's own; `other`: anyone else),
  what the path is (`doc`, `picture`, `copy`, or `unknown` - anything else in `docs/`,
  `isInDocs()`: either spelling, compared without case, the default location's pattern
  `isDefaultDocs()` where the folder is unknown), whether it is recorded as served or
  marked refused, the original's verdict now (asked only where it can matter), the hook's
  question, the engine's verdict on the path - and rules.ts `decideHanded()` decides,
  pure, with a complete table test. In short: an engine deny always stands; `handover` →
  allow; `own` → deny (`ownReason()`), never an ask, as the engine answers yes to a question
  on that call; `rewritten` → the original's deny, its question or a hook's question asks naming
  it, else allow (a copy: the engine decides); `other` → a copy follows its original then
  the engine; a refused original's files → deny; anything not recorded as served → ask
  (`unknownReason()`); a denied original → deny; a served picture of an allowed original
  → allow; a served `doc.md` (read through its original) or a picture of an original that
  asks → ask naming the original. A path outside `docs/` that is no copy goes to the
  engine. Its `.catch` asks for a path in `docs/`. A stopped copy keeps the guard from
  memory only (no `where` call, no verdicts): recorded and refused paths and `docs/` ask
  or deny, copies go to the engine.
- **`tool.check` for Grep, Glob, Edit, Write, NotebookEdit** (by name, whatever the build
  has; this one has no Grep or Glob tool): a call reaching `docs/` (`docsTarget()`: Grep
  from a folder in it or holding it, a path or absolute pattern of Glob in it, an edit or
  write of a file in it) → ask, an engine deny standing. Bash is the engine's own
  permission; VeroDotto does not judge commands.
- Reasons and refusals (`askReason()`, `unknownReason()`, `deniedText()`, `asksText()`,
  `changedInputReason()`, `unhookedReason()`, `ownReason()` in rules.ts) name a file through `quoted()`:
  JSON quoting, with format and line-separator characters as `\uXXXX`.
- **The band's lifetime**: each item is stamped with `$.clock.now()` and the prompt it
  appeared at (`view.prompts`). `turn.complete` (main agent) sets `view.isBandStale`; the
  next prompt's first event - a mention, the submit, or a band-drawing Read - counts the
  prompt and drops the items that are neither within the last `BAND_PROMPTS` (2) prompts
  nor younger than `bandSeconds` (`freshBand()`); × drops them all. Never done at submit
  unconditionally: see the event-order gotcha.
- `prompt.submit` → `freshBand()`; `findPaths()` on the text (fenced code and `@`
  mentions left out), resolved against the session root, existing, convertible and not
  denied to Read (`$.tool.check`), at most 10 (a `call`-route format is skipped where the
  organization's hooks check Read, `isOrgGated()`): one context line each, never the
  content, kept in `written` so its Read draws a row; a background conversion kept in
  `pending` (module-level) for the Read that follows only when the verdict is `allow`.
  An original that asks is converted at its Read: on the `run` route at `tool.run`, after
  the answer; on the `call` route (the eight `READ_REFUSED` formats) at `tool.call`, before
  the person answers, and served only after. Such a conversion
  records nothing; the Read takes it through `readOutcome()`, the one place `pending` is
  taken from, which marks it refused instead when the original is denied. Also carries the system note (`systemNote()`,
  generated from `CONVERTED`) as context on the first prompt of each conversation that
  finds the converters ready, not stopped or paused (`isNoteSent`). The note and the
  queued pictures lines ride only the person's own prompt (`e.origin.kind` composer,
  bridge or sdk, `OWN_ORIGINS`, and not `isMeta`); they are taken out before `next` and
  put back when the prompt fails or is dropped, so no two prompts carry them.
- `tool.call {Bash}` → runs unchanged; afterwards, for a parser command (`unzip`,
  `python`, `pandoc`, `pdftotext`, …) naming an existing document, one note per file per
  session.
- `ui.render AbovePrompt` → VeroDotto's rows - paused, setup, files - each led by a dim
  `VeroDotto` label like VeroDiff's, then **what `next(e)` drew beneath** (VeroDiff's
  row), in one column: the band is one site every plugin's hook passes in turn, and a
  hook that drew alone hid every plugin below it until its row was closed. Keys carry
  `vd-` so they never clash with another plugin's (both had `hide-band`). Files row:
  the band (`bandLine()`), Save markdown next to original (one converted
  file; labelled Update <name>.md when a stale copy was passed over), Yes / No, ×. `⚠` is always
  followed by two spaces (`WARN`): terminals draw it over the next cell;
  `next(e)` with nothing to show; steps aside for a survey.
- `command.run` → status, `on`, `off`, `stats`, `show`, `save`, `images`, `setup`, `clean`, `purge`.
  `show`, `save`, `images`, `setup`, `clean` and `purge` act only for the person's own
  command (`e.origin.kind` in `OWN_ORIGINS`, `PERSON_ONLY`); `show`'s answer is
  `isTextDisplayOnly` (in no request) and names no cache path.
  `off` sets `view.isPaused`: every hook passes through as when stopped (`isIdle()`), the
  band shows a paused row with **Resume**; `session.end` (and `/clear`) turns it back on.
- `session.end` (also `/clear`) → band, `toldAbout` and session stats emptied;
  `isNoteSent` cleared, so the new conversation's first prompt carries the note;
  `withImages`, `imageNotes`, `redirects`, `refused`, `serving`, `pending` and `written`
  emptied (`rewriting` is not: each call takes its own id out).

**Source check** (`hooks/source-check.ts`, the canonical copy is
`VeroPlugins/shared/hooks/source-check.ts`; never edit it here). `checkSource()` runs first
in `session.start` and again on `turn.start` - every turn while stopped, at most every
10 s (`RECHECK_MS`, `$.clock.now()`) while working: `sourceOf($.plugin.root)` reads the
marketplace off the root's `plugins/cache/<marketplace>/...` segment - `home` for
`vero-plugins`, `foreign` for any other, `dev` for a root outside the cache
(`--plugin-dir`, `claude plugin test`). A `dev` copy also reads `VERO_TEST_ROOT`
(`$.env.get`, the test seam; only a dev copy consults it, so no installed copy can opt
out). A `home` copy then reads `$.settings.read({ source })` for `user`, `project` and
`local` and `legacyCopies()` finds an older copy of `vero-dotto` still enabled from another
marketplace (`view.legacy`), counted only when its install folder exists
(`$.fs.exists(cacheDirOf())`, a failed check counting as absent), so a settings line alone
never stops the plugin. Stopped = `foreign` or a legacy copy: every hook's first line
is `next(e)` (no status call, no setup, no conversion, no note, no prune, nothing written
to the cache); `session.start` registers the command and shows one toast; `/vero-dotto`
answers `stoppedMarkdown()` / `legacyMarkdown()` whatever the subcommand; the band draws
the stopped row every session, with no × - `stoppedBand()` and a button per command
(`vd-move:1..4`, `MOVE_LABELS`) that fills `moveSteps()` into the prompt box with
`$.prompt.fill` (`replace`), or `legacyBand()` and one per command (`vd-move:remove-1..2`,
`removeSteps()`); the old marketplace's removal is offered only for one named `vero…`
(`isVeroMarketplace()`), as any other may hold plugins the person uses; a draft in the box is asked about first (`view.confirmingFill`,
`REPLACE_QUESTION`, `vd-move:replace` / `vd-move:cancel`); a refused fill toasts
`fillRefusedToast()`. Nothing runs by itself. The next `turn.start` after the move
resumes normal work, preparing as a session start would.

**Pruning**: `session.start`, at most once a day (`prunedAt`), in the background:
`clean --days cacheDays --max-mb cacheMaxMb`. The toolchain is never pruned.

## Gotchas discovered the hard way

**Mod API (this build: Claude Code 2.1.299)**

- **`$` may only be passed to functions declared at the top level of the module.** A
  closure inside `register` taking `$` (`const setup = async ($) => ...`) fails the load:
  "$ is passed to "setup", which is not a function declared at the top of this file".
  Module-level `let` state is fine.
- **`prompt.compose` does not reach a user-installed plugin where an organization manages
  Claude Code** (`validate` says so; the debug log says `prompt.compose bypassed by
  cc-plugin-sec-default`, and the engine prints `vero-dotto: its prompt.compose hook was
  skipped` every session). So VeroDotto has no `prompt.compose` hook: the system note
  rides the first prompt of each conversation as context, on every machine.
- **A string literal in an `update()` callback widens to `string`** and fails the atom's
  union type; `patch($, { ready: 'yes' })` (a `Partial<View>` merge) keeps it narrow.
- **Name the command by a literal** in `$.command.register` and the `command.run`
  matcher, or `validate` lists the hook as a gate without `.catch`.
- **Every hook but `session.start`, `turn.start` and `session.end` ends with a `.catch`.**
  A hook that throws is skipped; `claude plugin validate` flags `ui.close`, `tool.call`
  and a render that replaces the engine's drawing without one. The handler is `next(e)`
  on the engine's own events (there it answers what the hook's own `next` settled to and
  runs nothing twice), `{ text: TOAST.error }` for `/vero-dotto`; the read path's are the
  exception above. A promise nobody awaits ends in a `.catch` too: a press goes through
  `pressed()`, and a toast built from a read that may have fallen back is never empty.
- **Never declare `hooks` in `plugin.json`**; `hooks.json` names the module and nothing
  else (smoke asserts it). **No top-level `bin/`.** **The catalog is VeroPlugins; never
  `version` in its entry.** Carried over from VeroDiff.
- **A plugin cannot read its own provenance.** `$.plugin` has `name` and `root` only;
  the `<name>@<marketplace>` string exists on the `plugin.register` event, which a plugin
  cannot hook for itself. The path is the source check.
- **`$.settings.read({ source: 'user' | 'project' | 'local' })`** gives that one file's
  object, `enabledPlugins` included, with no prompt; a scope with no file answers `{}`.
- **`$.env.get` takes a literal name** (`validate` lists them); the fake world answers
  `env.get` itself rather than `mock.env`, so a test can move `VERO_TEST_ROOT` mid-session.
- **`prompt.fill` is an event, not an op**: the hook beneath answers `{ isFilled, text }`,
  not `{ value }`; `prompt.read` is an op and answers `{ value }`.
- **The band is short by design**: one line at the terminal's width, so it carries the
  gist (`≈ 41 vs 391 tokens (−90%) · lost: 1 formula`) and the model's note carries the
  detail (`1 formula with no saved result (formula shown)`, via `shortLost()` for the
  band). The owner found the long form wrapping past the button.
- **A toast is one line, cut to the terminal's width**, and `$.ui.status` was not seen
  at all in the owner's live run. So progress and anything long go to the band; every
  toast is one short line (a test holds them to 60 characters) and points to the band or
  `/vero-dotto` for the rest. `$.ui.status` is not used (VeroDiff: it also draws as
  `⚠ <plugin>: …`).
- **`$.process.spawn` beneath the plugin in a test** is an async generator that yields
  `{ stream, text }` and returns `{ value: { code, signal } }` - `{ value }` like any op.
- **Test kit**: an op beneath the plugin answers `{ value }`, an event its result; one
  hook per event per test (a second `on('prompt.submit')` fails the load - record in
  `fakeWorld` instead); background work settles only across further round trips
  (`settle()` runs `/vero-dotto stats` a few times); `mock.clock` holds the guard's
  1-second wait until the test advances it; options go in `test(name, { options }, body)`;
  `$.prompt.compose` needs a full input (`promptModel` and all).

**Phase 0 answers** (checked headless with `claude -p --plugin-dir`, 2026-10-14)

1. `prompt.mention` redirected to `~/.cache/verodotto/...`: read with no permission
   prompt; the model got the markdown and the context.
2. `tool.call {Read}` rewritten to the cache path: no denial, once the `tool.check {Read}`
   hook answers the cache path with the original's verdict. The model's tool call still
   shows the original path; the result is the markdown.
3. Read on a `.docx` without the plugin: `This tool cannot read binary files. The file
   appears to be a binary .docx file. Use a skill for this file type if one is available,
   or a shell command or script that can read the format.` (quoted in the README).
4. `offset`/`limit` pass through; a PDF read with `pages` is never redirected (tests).
7. The note rides the first prompt of each conversation as context; see the
   `prompt.compose` gotcha above.

- **A repeat read sends nothing.** The engine answers a Read of a file the model holds
  unchanged with `file_unchanged`, and a repeated mention with `already_read_file`; the
  band then says `<name> already read, nothing sent`, and stats
  count no read and no saving. Band and stats are written after `next`, from what was
  actually sent - not before, from the outcome.
- **Read refuses a binary extension before any gate** (engine 2.1.333: Read's
  `validateInput`, then PreToolUse, then the permission decision, then `tool.run`). So
  `tool.run` never sees a Read of a `.docx`; the `call` route's rewrite at `tool.call` is the
  only way to serve one, and what it leaves is exactly this, for the eight `READ_REFUSED`
  formats VeroDotto converts. Shown the ORIGINAL: deny and ask rules and the mode (the
  `tool.check` hook decides from the original's verdict), and the `classic.PreToolUse`
  hooks beneath VeroDotto - PreToolUse hooks in the person's user, project and local
  settings, and plugins seated beneath. Shown the CACHE path: every plugin's `tool.run`
  and `tool.judge` hooks; `tool.call` hooks of plugins seated beneath; every plugin's
  `tool.check` hook; `classic.PermissionRequest` hooks, the person's own PermissionRequest
  settings hooks included (one keyed on paths answers for the cache path); the
  `classic.PreToolUse` hooks of plugins seated ABOVE VeroDotto, which includes a guard plugin
  an organization force-installs; and managed settings PreToolUse hooks, which run above
  every plugin - for those the rewrite is skipped where `hasOrgReadHook()` finds one
  (`org-hooks`). The hook entries of plugins an organization force-installs are not in
  `$.settings.read({ source: 'policy' })`, and the API offers no way to read them: a
  plugin's `plugin.register` (with its `provides.hooks`) is seen only for plugins loading
  after the hooking one, and a managed plugin loads before. So such a plugin's hooks are
  not detected and see the cache path. A "don't ask again" answer to a VeroDotto question
  can leave an allow rule for a cache path in the person's settings; it matters only after
  VeroDotto is uninstalled, as the cache path is then the engine's alone to judge. Mentions
  are judged by deny rules only, as in Claude Code itself (no `tool.call` and no PreToolUse
  for a mention; `prompt.attachment` comes after the engine's own read, which fails for
  these formats).
- **A `classic.PreToolUse` hook that changes `e` for `next` changes the call**: the test kit
  turns the changed envelope into `updatedInput`, so the re-pointing hook drops it.
- **Test kit vs engine**: a PreToolUse `ask` beneath the plugins is not folded into
  `tool.check`'s verdict in the kit (hence `hookAsk`, which does not depend on it), and
  `context` a `tool.run` hook returns is not seen in the result the test's `$.tool.call`
  gets (hence the context comes from the `tool.call` hook). A nested `$.tool.call` from a
  `tool.run` hook skips that hook and runs the plugin's other hooks, `next.origin.plugin`
  the plugin and a `tool_use_id` at `tool.check`.
- **A plugin's own `$.tool.call` is bound by no deny rule, and every ask on it becomes an
  allow** (the types of `$.tool.call`; not seen live): deny rules at every level bind only
  the model, no dialog opens, and a question - the engine's or a hook's, VeroDotto's own
  included - is answered yes. Only a `{ deny }` from a hook (or the tool) refuses it.
  `$.tool.check` still applies the rules. Two guards depend on this: `rulesDeny()` before
  the `run` route's nested Read, and `own` → deny in `decideHanded()`. The test kit binds
  a nested call by the rules; the world option `isOwnCallUnbound` runs it the engine's way.
- **The plan's "prompt.submit fires before mentions are read" is wrong** (debug log,
  2.1.300): `prompt.mention` settles first, then `prompt.submit`, then `turn.start`. A
  band cleared at submit was emptied right after the mention filled it - found live,
  missed by the tests, which raised the events in the plan's order. Tests now raise the
  engine's order.
- A redirected mention shows the **cache path** in the transcript
  (`Read ../vd-fresh/docs/<key>/doc.md (16 lines)`), checked live in the terminal.

Still open, for an interactive check: two `AbovePrompt` bands at once with VeroDiff, a
mention of a file over the engine's size limit (6), and how often the model reaches for
Bash without the note (8). The Bash nudge ships in 1.0 by the owner's decision.

**Shell and portability** (VeroDiff's, all apply)

- **Target bash 3.2** in every `.sh`: no `mapfile`/`readarray`, no fractional `read -t`,
  empty arrays as `${a[@]+"${a[@]}"}`, no quote in a comment inside a multi-line `$( )`.
  CI parses each script under `bash:3.2` in docker.
- **Cut text by characters, never `cut -c`** on user text (GNU cut counts bytes). The
  script cuts only hex hashes.
- **A path or key reaches awk through `ENVIRON`, never `-v`**: `-v` reads backslash
  escapes, so `a\b/doc.docx` and `a\\b/doc.docx` would match each other's row in `memo.tsv`,
  `saves.tsv` or `index.tsv`.
- **`$( )` drops every trailing line break**, and with it the end of a name that ends
  in one: `pwd -P` of a folder `d<LF>` reads as `d`. A path the script compares or deletes
  by is taken in with `capture VAR cmd …` (the output plus a sentinel, less exactly one
  line break, set with `printf -v`), or cut with `${p##*/}` / `${p%/}`; `dirname` and
  `basename` get `--`.
- **bash runs a trap only after the foreground command ends**: a TERM to a shell waiting
  for a `( … )` subshell is held until that subshell is done, and a KILL leaves it running.
  Save therefore works in the script's own process, starts its one child with `&` and
  waits with `wait` (which a trapped signal interrupts), and its traps only set a flag.
- **bash's `cd -P` and `pwd -P` work from the path text bash holds, not from `getcwd`**:
  after the shell's folder is renamed and a link put at its old name, `pwd -P` names the
  link's side. Save's path checks hold for links and names that are in the folder when it
  starts; a folder renamed or relinked by someone else while the save runs is outside what
  Save guards against (the README says so), and so is a hostile environment
  (`VERODOTTO_DIR`, `BASH_ENV`).
- **`sha256sum` and `shasum` prefix their line with `\\` when the file name holds a backslash**,
  which every Windows path does, so `sha256_file()` drops a leading backslash from the
  hash; the uv download's checksum check failed on the Windows runner with
  `got \\7c38...` before it did.
- **`sha256sum`, else `shasum -a 256`**; **GNU `stat -c`, else BSD `stat -f`**. macOS CI is
  the only place the second branches run.
- **On Windows** Claude Code runs Git Bash; the module calls `CLAUDE_CODE_GIT_BASH_PATH`
  when set, else `bash`. The script hands paths back through `cygpath -m` (`C:/…`, which
  Read opens) and takes them in through `cygpath -u`. uv for Windows is the `.zip`
  (`unzip`, else PowerShell's `Expand-Archive`); Windows on ARM uses the x64 build.
- **`.gitattributes` pinning `eol=lf` is load-bearing**; the fixtures are marked `-text`
  so their bytes never change.
- **Purge must not trust the path.** `is_cache_dir()` takes an absolute path named
  `verodotto`, or one whose `ready` starts with setup's own marker; it resolves the path
  (`pwd -P`) and refuses `/`, the physical `$HOME` and a symbolic link. The module's
  `isCacheDir()` holds the same name-or-marker rule and refuses before asking the script.
  `clean`, `remove_doc()` and `swap_doc()` assert it too before deleting or moving under
  `docs/`. Entries of `docs/` are taken as they are - never a glob with a trailing slash,
  which follows a link to a folder - and a link is skipped; `is_doc()` takes a
  `docs/<key>` only as a real folder whose `doc.md` and `meta.json` are regular files, so
  a link there is converted again, never served or saved. `swap_doc()` removes only a
  lock it took.
- **The script runs under `umask 077`**: the cache holds documents' full text. A copy
  saved next to an original, and its pictures folder, are written with the caller's
  umask, and never through a symbolic link. A cache made with looser modes is narrowed when the script converts or
  sets up (`tighten_cache()`, once: only while the folder is not 700, and only after
  `is_cache_dir()`): the folder and `docs/` to 700, its top-level files to 600 - never
  recursively, as `uv-cache/` is large. Not on Windows, where chmod changes nothing.

**Converters**

- **Why not markitdown**: it hard-requires magika → onnxruntime (~60 MB, and no wheels for
  some platforms, e.g. musl), its xlsx path needs pandas + numpy (~110 MB), and VeroDotto
  picks converters by extension anyway. pandoc (`pypandoc_binary`) alone was ~155 MB for
  odt and rtf. The lean stack measures ~240 MB in all: uv 38, Python 108, converters ~94.
- **A loaded odfpy document's `.text` is a text node**, not `office:text`: walk
  `doc.body.getElementsByType(office.Text)`. And odfpy text nodes have no `qname` - read
  it through `qname()`.
- **An ODF table often ends in a row repeated a million times** (`number-rows-repeated`):
  `ods_rows()` never expands an empty repeat, and caps any at 1,000.
- **An ODS cell without `office:value-type` is no data** to most readers; the fixture
  generator sets it, as every real file does.
- **pandoc writes an RTF fragment without `--standalone`** (no `{\rtf1` header), which no
  RTF reader takes; the fixture generator passes it. Real RTF files have the header.
- **EPUB package files are XML**, read with `html.parser` (no lxml needed); its
  `XMLParsedAsHTMLWarning` is silenced, and `<?xml ?>`/doctype/comment nodes are dropped
  in `html_to_md()` or they leak into the markdown.
- **The context says the markdown came from the cache.** Without it the model noticed the
  `doc.md` path in the cache and wondered whether it read the right file.
- **The unpacked-size guard trusts what the zip declares, and so does Python's
  `zipfile`**: it stops reading each member at its declared size (a member that inflates
  past it reads as damaged), so an archive that understates its sizes cannot unpack more
  than it declares. A PDF is not covered at all; the watchdog (`--timeout`) is what ends
  that.
- **`.msg` has no fixture**: nothing free writes one. `msg_md()` reads the MAPI streams
  (`__substg1.0_0037001F` subject, `1000` body, `0C1A`/`5D01` sender, `0E04`/`0E03`
  recipients, `__attach_version1.0_*` names); check it on a real file when touching it.
- **openpyxl writes formulas without cached values**, so a generated `.xlsx` shows `NaN`
  for them. Files saved by Excel or LibreOffice carry the values.

## Testing

```bash
tests/smoke.sh                              # verodotto.sh: bash + coreutils, fake uv
claude plugin test ./plugins/vero-dotto     # rules.ts, the source check's table, every hook, both surfaces
tests/convert.sh                            # every converter for real (network once)

claude plugin validate ./plugins/vero-dotto           # manifest, hooks module, state contract
claude plugin validate ./plugins/vero-dotto --strict  # for CI
```

Type-check: loading the plugin once with `--plugin-dir` in an interactive session lays
the engine's declarations into `plugins/vero-dotto/.claude-plugin/types/` (self-ignored)
and a `tsconfig.json` beside `plugin.json` (in `.gitignore`); then
`npx -p typescript tsc -p plugins/vero-dotto`.

Live, in a scratch repository with a fresh cache:

```bash
cd /some/test/repo
VERODOTTO_DIR=/tmp/vd claude --plugin-dir /path/to/VeroDotto/plugins/vero-dotto
```

Check: setup notice, progress, ready toast → `@spec.docx` → band, numbers, Save → a
second mention uses the sibling → a plain `"docs/other.docx"` → band + Read → the model
reading an `.xlsx` by itself → `/vero-dotto stats`, `show`, `clean`, `purge`. Also with
VeroDiff loaded: two bands, and VeroDiff's turn diff shows no cache files.

Add a case to `rules.test.ts` or `hooks.test.ts` for anything you fix in the module, to
`smoke.sh` for anything in `verodotto.sh`, and a fixture with `.expect` lines for a
converter change.

## Cutting a release

**Trigger.** The owner says "update version", "bump the version", "prepare a release" or
anything equivalent. Run the whole procedure; do not start it unprompted, and do not skip
steps because the change looks small.

### 1. Collect every change since the last release

```bash
# tags are plain `v<version>`, e.g. v1.0.0. A pattern that matches nothing fails silently
# and rebuilds a changelog for work already shipped, so keep these two in step.
LAST="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null)"
[ -n "$LAST" ] || LAST="$(git log -1 --format=%H \
    -S'"version"' -- plugins/vero-dotto/.claude-plugin/plugin.json)"

git log --no-merges --format='%h %s' "$LAST..HEAD"
git diff --stat "$LAST..HEAD"
git diff "$LAST..HEAD" -- plugins/vero-dotto
```

Read the diff, not only the subjects. Keep CI, tests and internal refactors out of the
user-facing notes.

### 2. Check the converters for updates

The Python pins live in `convert.py`'s PEP 723 header, which Dependabot does not read.
The header's `[tool.uv] exclude-newer` date freezes everything the pins pull in: nothing
published after it is installed. **The date moves together with the pins**: a pin bump
sets it to a recent day on which the new pins resolve (`tests/convert.sh` from scratch
proves it). Either change alters the header, so `ready`'s `expect` no longer matches and
every user sets up once more.

```bash
VD=~/.cache/verodotto
UV_CACHE_DIR=$VD/uv-cache UV_PYTHON_INSTALL_DIR=$VD/python \
  $VD/bin/uv pip list --outdated --python "$(ls -d $VD/uv-cache/environments-v2/convert-*/bin/python | head -n 1)"
```

Also the newest uv release (`UV_VERSION` and the seven SHA-256 values in
`verodotto.sh`, from the release's `.sha256` files). Propose any bump to the owner; a
changed header makes every user set up again on their next session (only what changed
downloads). Run `tests/convert.sh` from scratch after one.

### 3. Propose a number

| What changed | Bump |
| :-- | :-- |
| a command, option or output format removed or renamed; a cache layout an older release cannot read | major - `2.0.0` |
| a new command, option, format or capability | minor - `1.1.0` |
| fixes, converter pin updates, wording, docs, CI, tests only | patch - `1.0.1` |

### 4. Ask before editing anything

Put it to the owner with `AskUserQuestion`: the computed number first, the neighbouring
ones as alternatives, each labelled with why it fits. Their answer wins. Never bump
without a reply.

### 5. Make the edits

- **`plugins/vero-dotto/.claude-plugin/plugin.json`** - `version`. The only place a
  version has any effect. Never also in VeroPlugins' entry.
- **`plugins/vero-dotto/CHANGELOG.md`** - a new `## <version> - <YYYY-MM-DD>` at the top,
  user-facing, grouped, never raw commit subjects.
- Anything the release makes untrue in `README.md`, `plugins/vero-dotto/README.md` (keep
  them byte-identical) or this file.
- Run `tests/smoke.sh`, `claude plugin test ./plugins/vero-dotto`, `tests/convert.sh`
  and the two `claude plugin validate` commands, and report the result.

### 6. Hand back - never execute

No commit, no push, no tag. Stage the edits and hand the owner:

1. The one-line commit message.
2. **Release notes** for the GitHub Release body: the changelog entry as a standalone
   note, opening with one sentence on why anyone should care.
3. The commands:

```bash
git add -A && git commit -m "VeroDotto <version>" && git push
git tag v<version> && git push origin v<version>
gh release create v<version> --title "VeroDotto <version>" --notes-file notes.md
```

### What a release actually is

Users' marketplace is VeroPlugins, whose `vero-dotto` entry follows this repository's
**`main`** (`git-subdir`, no ref), so pushing a bumped `version` to `main` **is** the
release; the tag and the GitHub Release announce it, and the `v<version>` tag push runs
`release.yml`, which sends `plugin-released` to VeroPlugins so its CI re-checks the entry
(secret `VEROPLUGINS_DISPATCH_TOKEN` in this repository). A fix pushed without a version
bump reaches nobody (the cache is keyed by version, at
`~/.claude/plugins/cache/vero-plugins/vero-dotto/<version>/`), and unfinished work on
`main` ships the moment the version changes - keep it on a branch. Users update with
`/plugin marketplace update vero-plugins`, then `/plugin update vero-dotto@vero-plugins`,
and a restart.

## Open ideas, not implemented

- A preview pane for a conversion (1.1 candidate; the owner chose Save only for 1.0).
- OCR for scanned PDFs.
- `.doc` (Word 97) without LibreOffice.
- Grep coverage: searching inside documents' markdown.
- A weekly scheduled run of the Convert CI job, to learn early when a pinned download
  disappears.
