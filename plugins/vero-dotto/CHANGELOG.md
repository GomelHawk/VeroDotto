# Changelog

## 1.1.2 - 2026-12-03

### Fixed

- First-time setup on Windows works when the cache folder's path holds an apostrophe (a
  user folder such as `O'Neil`): the path handed to PowerShell for unpacking can no longer
  end its quotes.

## 1.1.1 - 2026-12-03

### Fixed

- **First-time setup on Windows with a Git Bash that has no `unzip`.** The downloaded
  `uv` is unpacked by PowerShell with paths it can read; it used to fail there and say
  `could not download uv`.
- **A setup that fails says what failed and what to do**: a download that did not work, a
  download that could not be unpacked, a checksum that differs - each with the way out
  (install `uv` yourself; one that is installed is used as it is). On Windows without Git
  for Windows the row says `Git for Windows is needed here`.

## 1.1.0 - 2026-12-02

### New

- **Pictures, when Claude needs them.** Claude gets a document's text with each picture
  saved as a file and linked where it stood, to open only the ones it needs - by default.
  The new **images** option turns it off; then a document with pictures shows **+ images**
  in the row above the prompt, and that button or `/vero-dotto images <file>` links them
  for one document. Works for Word, PowerPoint, Excel, OpenDocument text and slides, EPUB
  and PDF.
- **Saved copies keep their pictures.** **Save markdown next to original** and
  `/vero-dotto save` write the pictures the text links into a folder beside the copy
  (`spec.docx.images`), and the copy links them there.

### Changed

- **Your PreToolUse hooks see the original document.** When Claude opens a document, your
  hooks, your rules and Claude Code's question judge the original file by its own name,
  before anything is converted. Where your organization's hooks check Claude's reads, Word,
  Excel, PowerPoint, OpenDocument and EPUB files are not converted, and the row says why.
- When your rules ask before Claude reads a document named in your message, it is converted
  only after you answer.

- **Setup installs the same versions on every machine.** The libraries the converters
  rely on are now fixed by date, so a release published later never reaches your setup;
  the converters set themselves up once more after this update.

- **Documents convert right after `/clear`.** A document in the first prompt after
  `/clear` could be read as it is, with "not set up" in the row, although the converters
  were ready; VeroDotto now checks them at that first document.
- **No more "prompt.compose hook was skipped".** Where an organization manages Claude
  Code, every session showed `vero-dotto: its prompt.compose hook was skipped`. The short
  note that tells Claude to open documents with Read now always comes with your first
  message of a conversation - also the first one after `/clear` - so the message is gone.
- A copy installed from somewhere else offers to remove the marketplace it came from only
  when that marketplace holds Vero plugins only.

### Fixed

- A session, a turn and `/clear` go on even when Claude Code cannot save the plugin's
  state; `/vero-dotto` is always there.
- **Your permission rules decide about a markdown copy.** A `<file>.md` next to a document
  is read only where Claude Code's own rules allow it, and one that is a symbolic link is
  not used.
- **A document that would unpack to over 1 GB is not converted.** It is read as it is,
  and the row says why, instead of filling the memory while converting.
- **A document you deny to Claude is not converted.** VeroDotto leaves it alone instead
  of converting it first.
- **`/vero-dotto purge` deletes only VeroDotto's own cache.** A folder that is not one,
  your home folder under any spelling, or a symbolic link is refused.
- **Save never writes through a symbolic link.** A `<file>.md` that is a link is refused.
- **The cache is private to you.** Converted text is readable by your user only.
- **The note to open documents with Read is not lost** when the first message of a
  conversation fails; the next one carries it.
- A document your permission rules deny is not read in any other form either: not
  through an `@` mention, a markdown copy next to it, `/vero-dotto show`, `/vero-dotto
  save` or the row's Save.
- A converted document is read only while your rules allow its original: a rule you add
  later, or `/clear`, counts at once.
- The note to open documents with Read and the line that pictures were linked come only
  with a message you send yourself, and wait for the next one when a message does not
  go through.
- **+ images** and `/vero-dotto images` respect a pause, the size limit and a markdown
  copy next to the document, and a second press while the first is working is ignored.
- Two conversions of the same document at once no longer get in each other's way.
- A cache made by an earlier version is made private to you the next time VeroDotto
  converts.
- A document with many large pictures converts faster: pictures past the limits are left
  out without being read.
- A picture VeroDotto cannot count no longer stops a document from converting.
- A settings line naming a copy that is not installed no longer pauses the plugin.
- When your rules ask before Claude reads a document, Claude reading its converted text or
  a markdown copy next to it asks the same question, naming the original.
- A converted document is never read without a question where Claude Code's own rules
  would allow the cache but not the original.
- A file in VeroDotto's cache that VeroDotto did not just hand to Claude asks before it
  is read.
- A cache location inside your project, or a relative one, is not used; the default is.
- A converted file is used only when it is a regular file in the cache.
- `/vero-dotto save` and the row's Save do nothing for a document your rules ask about.
- A file in VeroDotto's cache asks before it is read under any spelling of its folder, and
  also when this copy of VeroDotto is paused by its source check.
- Searching, listing, editing or writing in VeroDotto's cache asks first.
- A cache location elsewhere in the repository you work in is not used; the default is.
- Without a home folder VeroDotto stops with a message instead of guessing a cache.
- File names in permission questions and refusals are quoted, with hidden characters shown.
- `/vero-dotto show` is shown to you only and no longer names the cache path; it does
  nothing for a document your rules ask about.
- When a hook, a rule or your answer turns down Claude reading a document, its converted
  text and pictures stay closed to Claude too, until the document itself is read again.
- Your organization's hooks for Read are recognised however their list of tools is
  written (`Edit, Read`, `Read | Write`).
- `/vero-dotto show`, `save`, `images`, `setup`, `clean` and `purge` run only when you
  type them.
- `/vero-dotto clean` and the daily clean-up delete only inside VeroDotto's own cache, and
  never follow a link out of it.
- Two conversions of the same document no longer remove each other's lock.
- A file name with control characters no longer stops the row above the prompt from
  showing.
- `./uninstall.sh --purge` with no terminal to ask on keeps the cache unless `-y` is
  given.
- A button in the row above the prompt that cannot do its work says so in a toast, and
  `/vero-dotto` answers in one line when it fails.

## 1.0.1 - 2026-10-20

### Changed

- **A Windows path works in a WSL session.** `C:\Users\…\spec.docx` written in a prompt
  on WSL is read under `/mnt/c/…`, so the row and the early conversion follow it as they
  do for any other path.
- **The row shows for documents Claude opens itself.** `bandForReads` is on by default;
  off keeps the row for documents named in your prompt only.
- **The row stays a while.** It survives your next two prompts, or two minutes, whichever
  is longer (`bandSeconds`), instead of going at the next prompt; × still closes it at once.
- **The move row has four buttons.** After the old copy is removed, a fourth button
  removes the marketplace it came from, so nothing of it stays behind. A copy from
  VeroPlugins that finds an older copy of itself offers the same two removals.

## 1.0.0 - 2026-10-14

Claude reads your documents as clean markdown - Word, Excel, PowerPoint, PDF,
OpenDocument, HTML, EPUB and e-mail - converted automatically, cached, with the token
saving shown.

### New

- **Documents become markdown wherever they reach Claude.** An `@spec.docx` mention, a
  path simply written in your prompt (`please summarise docs/spec.docx`, quoted, `~/…`,
  `C:\…`, `file://…` or a Markdown link), or a file Claude opens with Read on its own -
  each is read as markdown, with a note naming what markdown could not hold and where the
  original is.
- **The saving, above the prompt.** One row after a prompt that named documents:
  `VeroDotto spec.docx → markdown · ≈ 4.2k vs 31k tokens (−86%) · lost: 2 images`,
  with **Save markdown next to original** and **×**.
- **Save markdown next to original, and the sibling rule.** Save writes `spec.docx.md` beside the
  original, asking first if one exists; a `<file>.md` beside a document - saved or written
  by hand - is read instead of converting. When the original's content changed since,
  Claude reads a fresh conversion in that same request instead, your copy stays as it is,
  and **Update spec.docx.md** in the band replaces it after asking. A touch or a save
  without edits is no change: a saved copy remembers its original's checksum.
- **Formats.** `.docx`, `.pptx` (with speaker notes), `.xlsx`/`.xls`/`.ods` (a summary for
  large sheets), `.pdf`, `.odt`, `.odp`, `.rtf`, `.html`, `.epub`, `.msg`, `.eml`. A scanned
  PDF, a `.doc`, or a conversion that would save under 10% keeps the original, and the
  band says why. PDF tables come through as markdown tables, in reading order.
- **Big files are skipped, and you are told.** A document over 100 MB (`maxFileMb`) is
  read as it is, with a notice the first time and the reason in the band.
- **Set-up by itself.** The first session downloads a pinned, checksum-verified uv,
  Python 3.12 and lean converters (~240 MB, once) into `~/.cache/verodotto`, in the
  background. A row above the prompt follows it step by step with the time so far, and
  a short toast says when it starts and ends. A failure says why in that row, with
  **Retry**; it also retries in a later session. Closing a session mid-setup is safe:
  the next one starts again at once and resumes what was downloaded. `autoSetup` in
  `/config` turns it off.
- **Isolated.** Nothing changes outside that folder: no `PATH` or profile edits, no
  Python linked into `~/.local/bin` or registered with Windows, your own Python and
  `uv.toml` untouched. Conversions run offline.
- **Claude is told once.** A short note per session says to open documents with Read
  rather than unzipping or scripting them; a shell command that parses one anyway runs
  unchanged and is followed by a one-time reminder.
- **`/vero-dotto off` / `on`** - pause VeroDotto for the session and resume it, no
  restart; while paused the band says so, with **Resume**.
- **`/vero-dotto`** - status, `stats` (tokens saved this session and all time, per
  format), `show <file>`, `save <file>`, `setup`, `clean`, `purge`.
- **Options** in `/config`: `autoSetup`, `minSavingPercent`, `maxFileMb`, `maxSheetCells`,
  `maxSheetRows`, `maxTokens`, `bandForReads`, `cacheDays`, `cacheMaxMb`,
  `convertTimeoutSec`.
- **Cache by content.** The same bytes under two names convert once; conversions unused
  for 10 days, and the oldest past 100 MB, are removed daily. Nothing is ever written in
  your project except a copy you save.
- **One place to install from.** VeroDotto is installed from the VeroPlugins marketplace.
  A copy installed from anywhere else pauses and shows, above the prompt, the buttons
  that move it to VeroPlugins; a copy that finds an older copy of itself still enabled
  pauses too and names the command that removes it. Your converters and converted
  documents stay where they are.
- **Safe by construction.** Whatever fails - no network, no converters, a conversion that
  errs or times out - the original file is read as if VeroDotto were not there.
