import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { BandDraft, BandItem, Meta, Stats, View } from '../types'

import {
  CONVERTED,
  EMPTY_STATS,
  addKept,
  addRead,
  askReason,
  asksText,
  bandLine,
  bashNudge,
  baseName,
  changedOptions,
  classify,
  changedInputReason,
  configOf,
  convertedContext,
  decide,
  decideHanded,
  deniedText,
  fenceFor,
  findPaths,
  formatTokens,
  globRoot,
  hasPictureSupport,
  hasReadHook,
  isCacheDir,
  isDefaultDocs,
  isOtherInput,
  isParserCommand,
  isWithin,
  lostText,
  mdPathOf,
  mentionsOf,
  normPath,
  ownReason,
  parseConverted,
  picturePaths,
  picturesContext,
  plainPathContext,
  readRoute,
  refusedReason,
  remember,
  resolvePath,
  retryAfterMs,
  savingPercent,
  saveable,
  siblingContext,
  statsText,
  PAUSE,
  WARN,
  formatMb,
  setupLine,
  staleCopyContext,
  systemNote,
  unhookedReason,
  unknownReason,
  untrackedReason,
  withPictures,
} from './rules'
import type { Config, Converted, HandedInput } from './rules'
import {
  MOVE_LABELS,
  REMOVE_LABELS,
  REPLACE_NO,
  REPLACE_QUESTION,
  REPLACE_YES,
  RESTART_NOTE,
  cacheDirOf,
  fillRefusedToast,
  legacyBand,
  legacyCopies,
  legacyMarkdown,
  legacyToast,
  moveSteps,
  removeSteps,
  sourceOf,
  stoppedBand,
  stoppedMarkdown,
  stoppedToast,
} from './source-check'
import type { LegacyCopy, ScopeSettings, Source } from './source-check'

// VeroDotto: documents Claude cannot read well - Word, Excel, PowerPoint, PDF,
// OpenDocument, HTML, EPUB, e-mail - reach it as clean markdown. A mention, a path
// written in the prompt or the model's own Read is converted once (scripts/verodotto.sh,
// scripts/convert.py), cached in ~/.cache/verodotto, and the saving is shown in a band.
// Anything that fails passes the original file through, as if VeroDotto were not there.

const PLUGIN = 'vero-dotto'
const DISPLAY = 'VeroDotto'
// What the move leaves in place, named in the stopped message.
const KEEPS = "VeroDotto's converters and converted documents live in ~/.cache/verodotto"
// $.store keys, across sessions.
const PRUNED_AT_KEY = 'prunedAt'
const SETUP_FAILED_AT_KEY = 'setupFailedAt'
const SETUP_FAILURES_KEY = 'setupFailures'
const NOTICE_SHOWN_KEY = 'noticeShown'
const ALL_TIME_KEY = 'allTime'
const PRUNE_EVERY_MS = 24 * 60 * 60 * 1000
const SETUP_TIMEOUT_MS = 600_000
const QUICK_TIMEOUT_MS = 20_000
// Paths written in one prompt that are looked at; past it, the rest are left alone.
const MAX_PLAIN_PATHS = 10
const SHOW_LINES = 40

const INITIAL: View = {
  ready: 'unknown',
  failReason: '',
  lastTurn: [],
  confirmingSave: '',
  toldAbout: [],
  session: EMPTY_STATS,
  source: { kind: 'dev' },
  confirmingFill: '',
  isPaused: false,
  isBandStale: false,
  prompts: 0,
  setupStep: '',
  setupElapsed: 0,
  isSetupNoteHidden: false,
}
const view = atom({ plugin: 'vero-dotto', key: 'view' } as const, INITIAL)
const patch = ($: EngineInterface, fields: Partial<View>) => update($, view, cur => ({ ...cur, ...fields }))

const TOAST = {
  error: 'VeroDotto could not do that.',
}

const NO_GIT_BASH = 'Git for Windows is needed here - install it from git-scm.com, then restart Claude Code'

// Every press runs through here, so a failure is a toast rather than an unhandled
// rejection.
const pressed = ($: EngineInterface, work: () => Promise<unknown>) => () => {
  void work().catch(() => $.ui.toast(TOAST.error))
}

// The one way into verodotto.sh. On Windows Claude Code runs Git Bash, which may not be on
// PATH: CLAUDE_CODE_GIT_BASH_PATH names it when set.
async function bashPath($: EngineInterface): Promise<string> {
  return (await $.env.get('CLAUDE_CODE_GIT_BASH_PATH').catch(() => undefined)) || 'bash'
}

async function script($: EngineInterface, args: string[], timeoutMs = QUICK_TIMEOUT_MS) {
  return $.process.run([await bashPath($), `${$.plugin.root}/scripts/verodotto.sh`, ...args], {
    cwd: await $.session.root(),
    timeoutMs,
  })
}

async function homeOf($: EngineInterface): Promise<string> {
  return (await $.env.get('HOME').catch(() => undefined)) ?? (await $.env.get('USERPROFILE').catch(() => undefined)) ?? ''
}

// --- the source check ----------------------------------------------------------------

// Where this copy came from, and whether an older copy of it is still enabled. The path
// decides (hooks/source-check.ts); a development copy may be re-pointed through
// VERO_TEST_ROOT, the test seam - only a dev copy consults it, so no installed copy can
// opt out through it. A home copy then reads each scope's settings for an old copy.
async function checkSource($: EngineInterface): Promise<{ source: Source; legacy?: LegacyCopy }> {
  try {
    let root = $.plugin.root
    let source = sourceOf(root)
    if (source.kind === 'dev') {
      const testRoot = await $.env.get('VERO_TEST_ROOT').catch(() => undefined)
      if (testRoot) source = sourceOf((root = testRoot))
    }
    if (source.kind !== 'home') return { source }
    const sources: ScopeSettings[] = []
    for (const scope of ['user', 'project', 'local'] as const) {
      sources.push({ scope, settings: await $.settings.read({ source: scope }).catch(() => undefined) })
    }
    // an old copy counts only when its install folder exists: a settings line alone never pauses
    for (const legacy of legacyCopies(PLUGIN, sources)) {
      const dir = cacheDirOf(root, legacy.marketplace, PLUGIN)
      if (dir !== undefined && (await $.fs.exists(dir).catch(() => false))) return { source, legacy }
    }
    return { source }
  } catch {
    return { source: { kind: 'dev' } }
  }
}

function isStopped(v: View): boolean {
  return v.source.kind === 'foreign' || v.legacy !== undefined
}

// The stopped message: the command's answer and the README's text.
function stoppedText(v: View): string {
  if (v.legacy) return legacyMarkdown(DISPLAY, PLUGIN, v.legacy)
  return stoppedMarkdown(DISPLAY, PLUGIN, v.source.kind === 'foreign' ? v.source.marketplace : '', KEEPS)
}

// Decided at session.start and re-read on every turn.start, so an install or uninstall
// mid-session is picked up. One toast per session, when the copy first finds itself stopped.
// While a copy works, its source is re-read at most this often: another copy appearing
// beside it mid-session is rare, and the band tells the person to restart anyway. A
// stopped copy re-reads on every turn, so the old copy's removal is seen at the next Enter.
const RECHECK_MS = 10_000
let checkedAt = -Infinity
async function refreshSource($: EngineInterface, isSessionStart: boolean) {
  const was = await read($, view)
  const now = await $.clock.now()
  if (!isSessionStart && !isStopped(was) && now - checkedAt < RECHECK_MS) return
  checkedAt = now
  const { source, legacy } = await checkSource($)
  await update($, view, cur => ({ ...cur, source, legacy, confirmingFill: '' }))
  const v = await read($, view)
  if (!isStopped(v) || (isStopped(was) && !isSessionStart)) return
  if (legacy) $.ui.toast(legacyToast(DISPLAY, legacy), { timeoutMs: 8000 })
  else if (source.kind === 'foreign') $.ui.toast(stoppedToast(DISPLAY, source.marketplace), { timeoutMs: 8000 })
}

// The band's buttons fill one command into the prompt box; nothing runs by itself. A
// draft already there is asked about first.
async function fillCommand($: EngineInterface, cmd: string, isConfirmed: boolean) {
  const { text } = await $.prompt.read().catch(() => ({ text: '' }))
  if (!isConfirmed && text.trim() !== '' && text !== cmd) {
    await patch($, { confirmingFill: cmd })
    return
  }
  await patch($, { confirmingFill: '' })
  const filled = await $.prompt.fill({ text: cmd, mode: 'replace' }).catch(() => ({ isFilled: false }))
  if (!filled.isFilled) $.ui.toast(fillRefusedToast(DISPLAY))
}

// Whether this copy stands aside: stopped by the source check, or `/vero-dotto off`.
async function isIdle($: EngineInterface): Promise<boolean> {
  const v = await read($, view)
  return isStopped(v) || v.isPaused
}

// --- setup -------------------------------------------------------------------------------

async function checkStatus($: EngineInterface): Promise<{ state: string; ready: string }> {
  try {
    const out = await script($, ['status'])
    const [state = 'missing', ready = ''] = out.stdout.replace(/\r/g, '').split('\n')
    return { state: state.trim(), ready: ready.trim() }
  } catch {
    return { state: 'missing', ready: '' }
  }
}

// Runs setup in the background: never awaited by a hook, so the session works (passing
// files through) until it is done. The band above the prompt shows each step the script
// reports and the time it has taken; a toast says when it starts and how it ended - one
// short line each, as a toast is cut to one line.
async function runSetup($: EngineInterface, isAsked: boolean): Promise<string> {
  const startedAt = Date.now()
  await patch($, { ready: 'preparing', failReason: '', setupStep: 'starting', setupElapsed: 0, isSetupNoteHidden: false })
  if ((await $.store.get(NOTICE_SHOWN_KEY)) !== true) {
    await $.store.set(NOTICE_SHOWN_KEY, true)
    $.ui.toast('VeroDotto: one-time setup started, see above the prompt', { timeoutMs: 6000 })
  }
  const tick = $.clock.every(1000, () => {
    void patch($, { setupElapsed: Math.round((Date.now() - startedAt) / 1000) }).catch(() => undefined)
  })
  let failReason = ''
  let job: ReturnType<EngineInterface['process']['spawn']> | undefined
  // Past the limit the child is killed (leaving the loop ends it) and setup counts as failed.
  const limit = $.clock.after(SETUP_TIMEOUT_MS, () => {
    failReason = 'setup took over 10 minutes'
    void job?.return({ code: null, signal: 'timeout' }).catch(() => undefined)
  })
  try {
    job = $.process.spawn({
      argv: [await bashPath($), `${$.plugin.root}/scripts/verodotto.sh`, 'setup'],
      cwd: await $.session.root(),
    })
    let stdout = ''
    let pendingErr = ''
    let lastErr = ''
    for await (const chunk of job) {
      if (chunk.stream === 'stdout') {
        stdout += chunk.text
        continue
      }
      const lines = (pendingErr + chunk.text).split('\n')
      pendingErr = lines.pop() ?? ''
      for (const line of lines) {
        const step = line.match(/^step: (.+)$/)
        if (step?.[1]) await patch($, { setupStep: step[1].trim() })
        else if (line.trim() !== '') lastErr = line.trim()
      }
    }
    const end = await job.result
    const last = stdout.trim().split('\n').pop() ?? ''
    if (failReason === '' && (end.code !== 0 || last !== 'ready')) {
      failReason = last.replace(/^failed: /, '') || lastErr || 'setup failed'
    }
  } catch (err) {
    failReason ||= `setup did not finish: ${String(err)}`
  } finally {
    tick.cancel()
    limit.cancel()
  }
  // Windows' own bash.exe starts WSL, which cannot open the plugin's folder: its answer
  // names the Linux shell. Said as what the person can do about it.
  if (/^[A-Za-z]:[\\/]/.test($.plugin.root) && /^\/bin\/(ba)?sh: /.test(failReason)) failReason = NO_GIT_BASH
  if (failReason === '') {
    await $.store.set(SETUP_FAILURES_KEY, 0)
    await patch($, { ready: 'yes', failReason: '', setupStep: '' })
    $.ui.toast('VeroDotto is ready: documents now read as markdown')
    return 'VeroDotto is ready.'
  }
  const failures = Number((await $.store.get(SETUP_FAILURES_KEY)) ?? 0) + 1
  await $.store.set(SETUP_FAILURES_KEY, failures)
  await $.store.set(SETUP_FAILED_AT_KEY, Date.now())
  await patch($, { ready: 'failed', failReason, setupStep: '' })
  $.ui.toast('VeroDotto setup failed, see above the prompt', { timeoutMs: 6000 })
  const retry = isAsked ? '' : ' It tries again in a later session.'
  return `Setup failed: ${failReason}. Retry with /vero-dotto setup.${retry}`
}

// Whether this copy runs setup now; another session's is seen as `preparing` only.
let isSettingUp = false
// Whether this conversation was told to open documents with Read (systemNote()): once,
// as context on its first prompt while the converters can run - with them missing it
// would send the model to a Read that cannot help. A /clear starts a new conversation.
let isNoteSent = false
// The files whose skip (over maxFileMb) was toasted this session: once each.
const skipNotified = new Set<string>()
// --- the guard on cache paths -----------------------------------------------------------

// Paths this module handed over in an original's place, by where they really are, each
// with that original: a conversion's doc.md and the pictures its links name, recorded only
// once a Read of the original was delivered through the gates (`recordServed()`), and a
// markdown copy read in the original's place (`copy`, also under its own spelling). The
// tool.check hooks decide a Read of one by what it is and who asks (`judgeRead()`); any
// other path under VeroDotto's docs/ asks. Emptied by a /clear; the oldest go past the cap.
type HandedPath = { original: string; kind: 'doc' | 'picture' | 'copy' }
const redirects = new Map<string, HandedPath>()
const MAX_REDIRECTS = 5000
const redirect = (path: string, handed: HandedPath) => remember(redirects, path, handed, MAX_REDIRECTS)
// The conversions of originals whose last Read was refused - by a hook, a rule or the
// person - by where each file really is: a Read of one is denied until a Read of its
// original is delivered again. Emptied by a /clear; the oldest go past the cap.
const refused = new Map<string, HandedPath>()

// Exact, for a path recorded by where it really is.
const isUnder = (path: string, dir: string) => path.startsWith(`${dir}/`)

// VeroDotto's docs/ folder as the script names it (`where`, asked once) and where it
// really is (resolved until it exists).
let cacheWhere = ''
let docsDir: { named: string; real?: string } | undefined
async function docsOf($: EngineInterface): Promise<{ named: string; real?: string } | undefined> {
  if (docsDir?.real !== undefined) return docsDir
  cacheWhere ||= await script($, ['where']).then(out => (out.exitCode === 0 ? out.stdout.trim() : ''), () => '')
  if (cacheWhere === '') return undefined
  const named = `${normPath(cacheWhere)}/docs`
  const real = await $.fs.stat(named, { resolve: true }).then(st => st.realPath, () => undefined)
  docsDir = { named, ...(real !== undefined ? { real: normPath(real) } : {}) }
  return docsDir
}

// A cache file the module may hand over, by where it really is: a regular file, not a
// link, landing exactly where its name under docs/ says - never through a link to
// somewhere else.
async function servable($: EngineInterface, path: string): Promise<string | undefined> {
  const docs = await docsOf($)
  const named = normPath(path)
  if (docs?.real === undefined || !isUnder(named, docs.named) || /\/\.\.?(\/|$)/.test(named)) return undefined
  const st = await $.fs.stat(path, { resolve: true }).catch(() => undefined)
  if (st === undefined || st.kind !== 'file' || st.isLink || st.realPath === undefined) return undefined
  const real = normPath(st.realPath)
  return real === docs.real + named.slice(docs.named.length) ? real : undefined
}

// Whether a path names something in VeroDotto's docs/, by either spelling and in any case;
// where the folder is not known (the script could not say, or this copy is stopped and
// never asked), the default location's pattern stands for it.
function isInDocs(paths: (string | undefined)[]): boolean {
  return paths.some(p => {
    if (p === undefined) return false
    if (docsDir === undefined) return isDefaultDocs(p)
    return isWithin(p, docsDir.named) || (docsDir.real !== undefined && isWithin(p, docsDir.real))
  })
}

// Whether a search from this folder reaches docs/: it lies in it, or holds it.
function reachesDocs(path: string): boolean {
  if (isInDocs([path])) return true
  if (docsDir === undefined) return false
  return [docsDir.named, docsDir.real].some(d => d !== undefined && isWithin(d, path))
}

// Where a path really is, when it can be told.
async function realOf($: EngineInterface, path: string): Promise<string | undefined> {
  return $.fs.stat(path, { resolve: true }).then(st => (st.realPath !== undefined ? normPath(st.realPath) : undefined), () => undefined)
}

// Documents whose + images conversion is running: a second press waits for it.
const picturing = new Set<string>()
// This conversation: the originals the person asked to read with their pictures, and the
// line their next prompt carries for each, telling the model so.
const withImages = new Set<string>()
const imageNotes = new Map<string, string>()
// Where the person's own prompt comes from: typed here, through Remote Control, or the
// SDK host's own turn (`claude -p`).
const OWN_ORIGINS: readonly (string | undefined)[] = ['composer', 'bridge', 'sdk']
// The subcommands that act only for the person's own command.
const PERSON_ONLY: readonly string[] = ['show', 'save', 'images', 'setup', 'clean', 'purge']
const MB = 1024 * 1024

async function setup($: EngineInterface, isAsked: boolean): Promise<string> {
  if (isSettingUp) return 'VeroDotto is already preparing its converters.'
  isSettingUp = true
  try {
    return await runSetup($, isAsked)
  } catch {
    return 'Setup could not run.'
  } finally {
    isSettingUp = false
  }
}

// session.start: ready, or whether setup should start now (autoSetup, and past the
// back-off of earlier failures). The check is one quick script call, awaited; setup
// itself never is.
async function prepare($: EngineInterface, cfg: Config): Promise<boolean> {
  const { state } = await checkStatus($)
  if (state === 'ready') {
    await patch($, { ready: 'yes' })
    return false
  }
  if (state === 'preparing') {
    await patch($, { ready: 'preparing' })
    return false
  }
  if (!cfg.autoSetup) {
    await patch($, { ready: 'off' })
    return false
  }
  const failures = Number((await $.store.get(SETUP_FAILURES_KEY)) ?? 0)
  const failedAt = Number((await $.store.get(SETUP_FAILED_AT_KEY)) ?? 0)
  if (failures > 0 && Date.now() - failedAt < retryAfterMs(failures)) {
    await patch($, { ready: 'failed', failReason: 'the last setup failed; retry with /vero-dotto setup', isSetupNoteHidden: true })
    return false
  }
  return true
}

// prepare, then setup in the background where it says so.
async function startUp($: EngineInterface, cfg: Config) {
  if (await prepare($, cfg).catch(() => false)) {
    await patch($, { ready: 'preparing' })
    void setup($, false)
  }
}

// A /clear goes on under a new session with no session.start, and a respawned worker
// starts from INITIAL: a view still `unknown` asks the status at its first document.
// The files of one prompt arrive together, so they share one check.
let startingUp: Promise<void> | undefined
async function readyNow($: EngineInterface, cfg: Config): Promise<View['ready']> {
  if ((await read($, view)).ready === 'unknown') {
    startingUp ??= startUp($, cfg).finally(() => (startingUp = undefined))
    await startingUp
  }
  return (await read($, view)).ready
}

// Conversions unused for cacheDays go, then the least recently used past cacheMaxMb: at
// most once a day, in the background.
async function pruneCache($: EngineInterface, cfg: Config) {
  try {
    const last = Number((await $.store.get(PRUNED_AT_KEY)) ?? 0)
    if (Date.now() - last < PRUNE_EVERY_MS) return
    await $.store.set(PRUNED_AT_KEY, Date.now())
    await script($, ['clean', '--days', String(cfg.cacheDays), '--max-mb', String(cfg.cacheMaxMb)], 120_000)
  } catch {
    // a missed prune is tried again tomorrow
  }
}

// --- converting ----------------------------------------------------------------------

// What VeroDotto makes of one file. `pass`: not a document of ours, read as it is.
type Outcome =
  | { kind: 'pass' }
  // `staleCopy`: the hand-kept copy beside it, older than the original, which was not used;
  // `mdReal` and `pictureReals`: where the doc.md and the pictures it links really are
  | { kind: 'served'; md: string; conv: Converted; staleCopy?: string; mdReal: string; pictureReals: string[] }
  | { kind: 'sibling'; md: string; isStale: boolean }
  | { kind: 'kept'; reason: NonNullable<BandItem['reason']>; conv?: Converted; sizeMb?: number; limitMb?: number }

// The hand-kept copy beside a document, and whether its original changed since. A copy
// VeroDotto saved is compared by content (the original's checksum then and now: a touch
// or a save without edits is no change); one written by hand, by file dates.
async function siblingOf($: EngineInterface, path: string): Promise<{ md: string; isStale: boolean } | undefined> {
  const md = `${path}.md`
  if (!(await $.fs.exists(md).catch(() => false))) return undefined
  // a copy that is a symbolic link may lead anywhere: never read in the original's place
  if ((await $.fs.stat(md).catch(() => undefined))?.isLink) return undefined
  // read in the original's place, so a Read of it is judged by the original's verdict too
  const real = await $.fs.stat(md, { resolve: true }).then(st => st.realPath, () => undefined)
  for (const key of [normPath(md), ...(real !== undefined ? [normPath(real)] : [])]) redirect(key, { original: path, kind: 'copy' })
  const said = await script($, ['sibling', path]).then(out => out.stdout.trim(), () => 'unknown')
  if (said === 'fresh' || said === 'stale') return { md, isStale: said === 'stale' }
  // A stat that fails (the module reloading mid-read) leaves the copy in use, never
  // sends the read on to converting.
  const [orig, copy] = await Promise.all([$.fs.stat(path).catch(() => undefined), $.fs.stat(md).catch(() => undefined)])
  if (copy !== undefined && copy.kind !== 'file') return undefined
  return { md, isStale: orig !== undefined && copy !== undefined && orig.mtimeMs > copy.mtimeMs }
}

// A Read of the original, as the engine's rules judge it now.
async function verdictOf($: EngineInterface, path: string): Promise<'allow' | 'ask' | 'deny'> {
  return (await $.tool.check({ tool: 'Read', input: { file_path: path } }).catch(() => ({ decision: 'ask' as const }))).decision
}

// The paths the tool.run hook is asking the engine about just before its own Read of them;
// the tool.check hook passes that one query beneath it.
const probing = new Set<string>()

// Whether the rules deny VeroDotto's own Read of `path`, asked before it is made: the engine
// binds that Read by no deny rule and answers yes to any question on it, while a query
// (`$.tool.check`) applies the rules. A query that fails counts as a deny.
async function rulesDeny($: EngineInterface, path: string): Promise<boolean> {
  probing.add(path)
  try {
    return (await $.tool.check({ tool: 'Read', input: { file_path: path } })).decision === 'deny'
  } catch {
    return true
  } finally {
    probing.delete(path)
  }
}

const DENIED_TOAST = 'VeroDotto: reading that file is denied'
const ASKS_TOAST = 'VeroDotto: your rules ask before reading that file'

// `images`: the variant whose pictures are files beside it, linked from the markdown.
async function convert($: EngineInterface, cfg: Config, path: string, images = false): Promise<Converted | undefined> {
  const out = await script(
    $,
    [
      'convert', path,
      '--max-sheet-cells', String(cfg.maxSheetCells),
      '--max-sheet-rows', String(cfg.maxSheetRows),
      '--max-tokens', String(cfg.maxTokens),
      '--timeout', String(cfg.convertTimeoutSec),
      ...(images ? ['--images'] : []),
    ],
    (cfg.convertTimeoutSec + 15) * 1000,
  )
  return out.exitCode === 0 ? parseConverted(out.stdout) : undefined
}

// `verdict`: the original's, where the caller asked already. A file the person's rules
// deny is passed on untouched, on every route: nothing converted, served or read in its
// place, not even a markdown copy next to it.
async function outcomeOf($: EngineInterface, cfg: Config, path: string, verdict?: 'allow' | 'ask' | 'deny'): Promise<Outcome> {
  const kind = classify(path)
  if (kind === 'keep') return { kind: 'pass' }
  if ((verdict ?? (await verdictOf($, path))) === 'deny') return { kind: 'pass' }
  if (kind === 'doc') return { kind: 'kept', reason: 'doc' }
  // A current hand-kept copy is read in the original's place. One whose original changed
  // since is not: a fresh conversion is read in the same request - the person's copy is
  // left as it is (it may hold edits) and the band offers to update it. Only where no
  // conversion can be made is the old copy read, with the warning.
  const sibling = await siblingOf($, path)
  if (sibling && !sibling.isStale) return { kind: 'sibling', ...sibling }
  const fresh = await convertOutcome($, cfg, path, sibling !== undefined)
  if (sibling && fresh.kind !== 'served') return { kind: 'sibling', ...sibling }
  return fresh.kind === 'served' && sibling ? { ...fresh, staleCopy: sibling.md } : fresh
}

// Only through outcomeOf, which has judged the original.
async function convertOutcome($: EngineInterface, cfg: Config, path: string, hasCopy: boolean): Promise<Outcome> {
  // Really big files are rare and handled by hand: skipped, and the person is told once.
  const size = (await $.fs.stat(path).catch(() => undefined))?.size ?? 0
  if (size > cfg.maxFileMb * MB) {
    const sizeMb = size / MB
    if (!skipNotified.has(path)) {
      skipNotified.add(path)
      $.ui.toast(`VeroDotto skipped ${baseName(path)}: ${formatMb(sizeMb)} MB > ${formatMb(cfg.maxFileMb)} MB`, { timeoutMs: 8000 })
    }
    return { kind: 'kept', reason: 'too-large', sizeMb, limitMb: cfg.maxFileMb }
  }
  const ready = await readyNow($, cfg)
  if (ready === 'preparing') return { kind: 'kept', reason: 'preparing' }
  if (ready !== 'yes') return { kind: 'kept', reason: 'not-ready' }
  // with its pictures where they are wanted
  const isWanted = hasPictureSupport(path) && (cfg.images || withImages.has(path))
  const conv = await convert($, cfg, path, isWanted).catch(() => undefined)
  if (!conv) return { kind: 'kept', reason: 'failed' }
  const decision = decide(conv.meta, cfg.minSavingPercent)
  // a document that has a markdown copy is wanted as markdown, whatever the saving
  const isKept = !decision.serve && !(hasCopy && decision.reason === 'small-saving')
  if (isKept && !decision.serve) return { kind: 'kept', reason: decision.reason, conv }
  const md = mdPathOf(conv.docDir)
  // only a cache file that is what its name says is handed over; a picture that is not
  // is left out, and a Read of it asks
  const mdReal = await servable($, md)
  if (mdReal === undefined) return { kind: 'kept', reason: 'failed' }
  const pictureReals: string[] = []
  for (const picture of picturePaths(conv)) {
    const pictureReal = await servable($, picture)
    if (pictureReal !== undefined) pictureReals.push(pictureReal)
  }
  return { kind: 'served', md, conv, mdReal, pictureReals }
}

// A Read of `original` was delivered through the gates with this outcome: its doc.md and
// pictures are recorded as handed over (a markdown copy is recorded by siblingOf()), and
// a refusal of the original is lifted. The one place a conversion is recorded.
function recordServed(original: string, outcome: Outcome) {
  for (const [path, was] of [...refused]) if (was.original === original) refused.delete(path)
  if (outcome.kind !== 'served') return
  redirect(outcome.mdReal, { original, kind: 'doc' })
  for (const picture of outcome.pictureReals) redirect(picture, { original, kind: 'picture' })
}

// A Read of `original` was refused: the conversion made for that Read, and any handed over
// before, are refused until a Read of it is delivered again.
function markRefused(original: string, outcome: Outcome) {
  const paths: [string, HandedPath['kind']][] = [...redirects].filter(([, was]) => was.original === original && was.kind !== 'copy').map(([path, was]) => [path, was.kind])
  if (outcome.kind === 'served') paths.push([outcome.mdReal, 'doc'], ...outcome.pictureReals.map((p): [string, 'picture'] => [p, 'picture']))
  for (const [path, kind] of paths) remember(refused, path, { original, kind }, MAX_REDIRECTS)
}

function itemOf(path: string, outcome: Outcome): BandDraft | undefined {
  const name = baseName(path)
  if (outcome.kind === 'pass') return undefined
  if (outcome.kind === 'sibling') return { name, path, state: 'sibling', isStale: outcome.isStale }
  if (outcome.kind === 'served') {
    const { meta, docDir } = outcome.conv
    return {
      name,
      path,
      state: 'converted',
      mdTokens: meta.mdTokens,
      origTokens: meta.origTokens,
      saving: savingPercent(meta.mdTokens, meta.origTokens),
      lost: meta.lost,
      docDir,
      ...(outcome.staleCopy ? { hasStaleCopy: true } : {}),
      ...(meta.pictures ? { pictures: meta.pictures } : {}),
      ...(meta.images ? { linked: meta.images.length } : {}),
    }
  }
  const meta: Meta | undefined = outcome.conv?.meta
  return {
    name,
    path,
    state: 'kept',
    reason: outcome.reason,
    ...(outcome.sizeMb !== undefined ? { sizeMb: outcome.sizeMb, limitMb: outcome.limitMb } : {}),
    ...(meta ? { saving: savingPercent(meta.mdTokens, meta.origTokens), mdTokens: meta.mdTokens, origTokens: meta.origTokens } : {}),
  }
}

// A file the model already holds unchanged: nothing was sent, nothing saved this time.
// Its conversion is still in the cache, so Save stays on offer, with its pictures where
// the conversion links them (`linked`).
function unchangedItem(path: string, outcome: Outcome): BandDraft {
  const conv = outcome.kind === 'served' ? outcome.conv : undefined
  return {
    name: baseName(path),
    path,
    state: 'unchanged',
    ...(conv ? { docDir: conv.docDir } : {}),
    ...(conv?.meta.images ? { linked: conv.meta.images.length } : {}),
  }
}

// The band keeps an item while it is newer than the last BAND_PROMPTS prompts or younger
// than `bandSeconds`, whichever keeps it longer, so a quick follow-up does not wipe a row
// the person has not read yet; × closes everything at once. A finished turn marks the
// band stale, and the next prompt's first event counts the prompt and drops what has aged
// out: the engine reads a prompt's @ mentions before it raises prompt.submit, so neither
// can be relied on to come first.
const BAND_PROMPTS = 2
async function freshBand($: EngineInterface, cfg: Config) {
  const now = await $.clock.now()
  await update($, view, cur => {
    if (!cur.isBandStale) return cur
    const prompts = cur.prompts + 1
    const lastTurn = cur.lastTurn.filter(it => prompts - it.prompt <= BAND_PROMPTS || now - it.at < cfg.bandSeconds * 1000)
    const confirmingSave = lastTurn.some(it => it.path === cur.confirmingSave) ? cur.confirmingSave : ''
    return { ...cur, isBandStale: false, prompts, lastTurn, confirmingSave }
  })
}

// One item into the band, replacing the same file's earlier one (a pending conversion),
// stamped with now and the current prompt.
async function showInBand($: EngineInterface, cfg: Config, item: BandDraft) {
  await freshBand($, cfg)
  const at = await $.clock.now()
  await update($, view, cur => ({ ...cur, lastTurn: [...cur.lastTurn.filter(it => it.path !== item.path), { ...item, at, prompt: cur.prompts }] }))
}

async function bumpStats($: EngineInterface, fn: (s: Stats) => Stats) {
  await update($, view, cur => ({ ...cur, session: fn(cur.session) }))
  const all = ((await $.store.get(ALL_TIME_KEY)) as Stats | undefined) ?? EMPTY_STATS
  await $.store.set(ALL_TIME_KEY, fn({ ...EMPTY_STATS, ...all }))
}

async function count($: EngineInterface, outcome: Outcome) {
  if (outcome.kind === 'served') {
    const { meta, isCached } = outcome.conv
    await bumpStats($, s => addRead(s, meta.ext, Math.max(0, meta.origTokens - meta.mdTokens), !isCached))
  } else if (outcome.kind === 'kept' && outcome.conv) {
    await bumpStats($, addKept)
  }
}

// What the model reads beside the file it was handed.
function contextOf(path: string, outcome: Outcome): string | undefined {
  if (outcome.kind === 'served') {
    const copy = outcome.staleCopy ? ` ${staleCopyContext(outcome.staleCopy)}` : ''
    return convertedContext(path, outcome.conv.meta) + copy
  }
  if (outcome.kind === 'sibling') return siblingContext(path, outcome.md, outcome.isStale)
  return undefined
}

// --- serving the model's Read --------------------------------------------------------

// A Read VeroDotto serves, by the call's tool_use_id (the same at every event of one call),
// from its first hook to the end of its tool.call: the route (rules.ts readRoute()), the
// original, what VeroDotto made of it, and for a call rewritten at tool.call the path it
// names now and a question a PreToolUse hook put about the original. The tool.call hook
// takes its entry out when the call ends, however it ends; a /clear empties the rest.
type Serving = { route: 'run' | 'call'; original: string; outcome?: Outcome; handed?: string; handedReal?: string; hookAsk?: string }
const serving = new Map<string, Serving>()
const MAX_SERVING = 200
const track = (id: string, entry: Serving) => remember(serving, id, entry, MAX_SERVING)
// The calls the tool.call hook rewrote and that have not ended, by tool_use_id: never
// capped and not emptied by a /clear, so a rewritten call whose `serving` entry is gone is
// still known as one (classic.PreToolUse refuses it).
const rewriting = new Set<string>()

// A path written in a prompt is converted in the background; the model's Read of it while
// that runs waits for it rather than converting twice. Emptied at each prompt and a /clear.
const pending = new Map<string, Promise<Outcome>>()

// The outcome for the model's Read of `path`, with the original's verdict: the conversion a
// prompt started for it, else one made now. For a denied original nothing is made, and what
// a prompt made of it is refused with it.
async function readOutcome($: EngineInterface, cfg: Config, path: string, verdict: 'allow' | 'ask' | 'deny'): Promise<Outcome> {
  const job = pending.get(path)
  pending.delete(path)
  if (verdict !== 'deny') return job ?? outcomeOf($, cfg, path, verdict)
  markRefused(path, (await job?.catch(() => undefined)) ?? { kind: 'pass' })
  return { kind: 'pass' }
}

// The path a call is handed in the original's place, and where it really is.
async function handedOf($: EngineInterface, outcome: Outcome): Promise<{ handed?: string; handedReal?: string }> {
  if (outcome.kind === 'served') return { handed: outcome.md, handedReal: outcome.mdReal }
  if (outcome.kind === 'sibling') return { handed: outcome.md, handedReal: await realOf($, outcome.md) }
  return {}
}

// Whether the organization's PreToolUse hooks may run for Read. Those hooks run above every
// plugin, so for a call rewritten at tool.call they would see only the cache path: then the
// formats Read refuses are not rewritten at all. Managed settings with no hooks file read as
// `{}`; a read that is refused cannot rule such a hook out.
async function hasOrgReadHook($: EngineInterface): Promise<boolean> {
  try {
    const policy = await $.settings.read({ source: 'policy' })
    return hasReadHook((policy as { hooks?: unknown } | undefined)?.hooks)
  } catch {
    return true
  }
}

// Whether the model's Read of `path` is left as it is because the organization's hooks may
// check Read: a format Read refuses would reach them only by its cache path. `memo` shares
// one settings read among the paths of one prompt.
async function isOrgGated($: EngineInterface, path: string, memo: { hasHook?: boolean } = {}): Promise<boolean> {
  if (readRoute(path) !== 'call' || classify(path) !== 'convert') return false
  return (memo.hasHook ??= await hasOrgReadHook($))
}

// After the model's Read ran: the band (a row already up for this file, or bandForReads),
// the counts, and the context, once per file per session. A Read refused or failed adds
// nothing for a served document; a document read as it is still says why.
async function reportRead<R extends { deny?: unknown; isError?: unknown; result?: unknown; context?: readonly string[] }>(
  $: EngineInterface,
  cfg: Config,
  path: string,
  outcome: Outcome,
  result: R,
  isInBand: boolean,
): Promise<R> {
  const band = async (item: BandDraft | undefined) => {
    if (item && (isInBand || cfg.bandForReads)) await showInBand($, cfg, item)
  }
  if (outcome.kind !== 'served' && outcome.kind !== 'sibling') {
    await band(itemOf(path, outcome))
    await count($, outcome)
    return result
  }
  if (result.deny !== undefined || result.isError) return result
  // the model holds this markdown already: the engine sent nothing again
  const isUnchanged = (result.result as { type?: string } | undefined)?.type === 'file_unchanged'
  await band(isUnchanged ? unchangedItem(path, outcome) : itemOf(path, outcome))
  if (!isUnchanged) await count($, outcome)
  const context = contextOf(path, outcome)
  if (context === undefined || (await read($, view)).toldAbout.includes(path)) return result
  await update($, view, cur => ({ ...cur, toldAbout: [...cur.toldAbout, path] }))
  return { ...result, context: [...(result.context ?? []), context] }
}

// --- the permission decision on cache paths ---------------------------------------------

type Verdict = { decision: 'allow' | 'ask' | 'deny'; reason?: string }

// A Read of a path VeroDotto may have handed over: what the path is and who reads it are
// gathered here, the decision is rules.ts decideHanded(); undefined leaves it to the
// engine. `beneath` is the engine's verdict on the path itself. A stopped copy serves
// nothing: it only keeps cache paths from being waved through, from what it holds.
async function judgeRead(
  $: EngineInterface,
  asked: string,
  id: string | undefined,
  isOwn: boolean,
  beneath: () => Promise<Verdict>,
): Promise<Verdict | undefined> {
  const isStoppedNow = isStopped(await read($, view))
  if (!isStoppedNow) await docsOf($)
  const real = await realOf($, asked)
  const byName = redirects.get(normPath(asked))
  const served = (real !== undefined ? redirects.get(real) : undefined) ?? (byName?.kind === 'copy' ? byName : undefined)
  const refusal = real !== undefined ? refused.get(real) : undefined
  // the path a call in flight is handing over in its original's place
  const isHandedBy = (entry: Serving | undefined) =>
    entry?.handed !== undefined && (entry.handed === asked || (real !== undefined && entry.handedReal === real))
  const kindOf = (entry: Serving): HandedPath['kind'] => (entry.outcome?.kind === 'sibling' ? 'copy' : 'doc')
  let caller: HandedInput['caller'] = 'other'
  let known: HandedPath | undefined = served ?? refusal
  const call = !isStoppedNow && id !== undefined ? serving.get(id) : undefined
  if (call?.route === 'call' && isHandedBy(call)) {
    // the model's Read of a format Read refuses, rewritten at tool.call
    caller = 'rewritten'
    known = { original: call.original, kind: kindOf(call) }
  } else if (isOwn) {
    // VeroDotto's own Read at tool.run, of what its call of the original hands over - a
    // doc.md only while it is still what its name says; any other is `own`
    const run = isStoppedNow ? undefined : [...serving.values()].find(entry => entry.route === 'run' && isHandedBy(entry))
    if (run !== undefined && (kindOf(run) === 'copy' || (real !== undefined && (await servable($, asked)) === real))) {
      caller = 'handover'
      known = { original: run.original, kind: kindOf(run) }
    } else caller = 'own'
  }
  if (known === undefined && !isInDocs([real, asked])) return undefined
  const kind = known?.kind ?? 'unknown'
  // the original's verdict now, asked only where it can change the answer
  const isAsking = known !== undefined && !isStoppedNow && caller !== 'handover' && caller !== 'own' && (caller === 'rewritten' || kind === 'copy' || (served !== undefined && refusal === undefined))
  const original = isAsking && known !== undefined ? await verdictOf($, known.original) : 'unknown'
  const engine = await beneath()
  const name = known?.original ?? asked
  const answer = decideHanded({
    caller,
    kind,
    isServed: served !== undefined,
    isRefused: refusal !== undefined,
    original,
    hookAsk: caller === 'rewritten' && call?.hookAsk !== undefined,
    engine: engine.decision,
  })
  if (answer === 'engine') return engine
  if (answer === 'allow') return { decision: 'allow' }
  if (answer === 'ask-original') return { decision: 'ask', reason: askReason(name) }
  if (answer === 'ask-unknown') return { decision: 'ask', reason: unknownReason(asked) }
  if (answer === 'deny-original') return { decision: 'deny', reason: deniedText(name) }
  if (answer === 'deny-own') return { decision: 'deny', reason: ownReason(asked) }
  return { decision: 'deny', reason: refusedReason(name) }
}

// The path in VeroDotto's docs/ a call of another file tool reaches, if any: a search
// (Grep) from a folder in it or holding it, a listing (Glob) in it, or an edit, a write or
// a notebook edit of a file in it - a write there could change what is served later.
async function docsTarget($: EngineInterface, tool: string, input: unknown): Promise<string | undefined> {
  const field = (key: string) => {
    const v = typeof input === 'object' && input !== null ? (input as Record<string, unknown>)[key] : undefined
    return typeof v === 'string' && v !== '' ? v : undefined
  }
  if (!isStopped(await read($, view))) await docsOf($)
  const root = await $.session.root()
  const home = await homeOf($)
  const base = resolvePath(root, home, field('path') ?? root)
  const targets: { path: string; isSearch: boolean }[] = []
  if (tool === 'Grep') targets.push({ path: base, isSearch: true })
  if (tool === 'Glob') {
    targets.push({ path: base, isSearch: false })
    const pattern = field('pattern')
    if (pattern !== undefined) targets.push({ path: globRoot(resolvePath(base, home, pattern)), isSearch: false })
  }
  for (const key of ['file_path', 'notebook_path']) {
    const path = field(key)
    if (path !== undefined && (tool === 'Edit' || tool === 'Write' || tool === 'NotebookEdit')) targets.push({ path: resolvePath(root, home, path), isSearch: false })
  }
  for (const { path, isSearch } of targets) {
    const real = await realOf($, path)
    if (isSearch ? reachesDocs(path) || (real !== undefined && reachesDocs(real)) : isInDocs([path, real])) return path
  }
  return undefined
}

// --- save ----------------------------------------------------------------------------------

// Copies the conversion to <original>.md, beside the original and nowhere else; asks
// before overwriting one that exists. A conversion with its pictures as files is saved
// with them, in <original>.images/ beside the copy, its links made relative to it; for
// an original whose name a link cannot hold (`refused: name`), the text without picture
// links is saved instead.
// Only for an original the rules let Claude read without a question: a copy is read in
// its place from then on.
// `confirmed`: what the person agreed to overwrite - the copy, its pictures, both, or
// everything (`/vero-dotto save <file> --force`); anything else found there asks again.
// `isJudged`: the caller has asked the original's verdict already.
async function save($: EngineInterface, cfg: Config, item: BandDraft, confirmed: '' | 'md' | 'images' | 'both' | 'all', isJudged = false): Promise<string> {
  const verdict = isJudged ? 'allow' : await verdictOf($, item.path)
  if (verdict !== 'allow') {
    $.ui.toast(verdict === 'deny' ? DENIED_TOAST : ASKS_TOAST)
    return verdict === 'deny' ? deniedText(item.name) : asksText(item.name)
  }
  if (!item.docDir) return `Nothing to save for ${item.name}.`
  const dest = `${item.path}.md`
  // as long as a conversion may take: a save copies every picture
  const force = confirmed === '' ? [] : confirmed === 'all' ? ['--force'] : ['--force', confirmed]
  const saveFrom = (docDir: string) => script($, ['save', docDir, dest, ...force], (cfg.convertTimeoutSec + 15) * 1000).then(out => out.stdout.trim(), () => 'failed')
  let said = await saveFrom(item.docDir)
  // the original changed since this conversion was made: the one of it as it is now is saved
  if (said === 'stale') {
    const fresh = (await convert($, cfg, item.path, item.linked !== undefined).catch(() => undefined))?.docDir
    said = fresh ? await saveFrom(fresh) : 'failed'
  }
  const isPlain = said === 'refused: name' && item.linked !== undefined
  if (isPlain) {
    const plain = (await convert($, cfg, item.path).catch(() => undefined))?.docDir
    said = plain ? await saveFrom(plain) : 'failed'
  }
  // the script names what is there: the copy, its pictures folder, or both
  const exists = /^exists (md|images|both)$/.exec(said)?.[1] as 'md' | 'images' | 'both' | undefined
  if (exists) {
    await update($, view, cur => ({ ...cur, confirmingSave: item.path, confirmingSaveOf: exists }))
    return exists === 'both' ? `${baseName(dest)} and ${item.name}.images exist.` : `${exists === 'md' ? baseName(dest) : `${item.name}.images`} exists.`
  }
  const saved = /^saved(?: (\d+))?$/.exec(said)
  await update($, view, cur => ({
    ...cur,
    confirmingSave: '',
    lastTurn: cur.lastTurn.map(it => (it.path === item.path && saved ? { ...it, isSaved: true, isStale: false } : it)),
  }))
  if (!saved) {
    $.ui.toast(`VeroDotto could not save ${baseName(dest)}`)
    // no answer: the script was stopped (a timeout) before it said anything
    const reason = said === '' ? 'stopped before it finished' : said
    return `Could not save ${baseName(dest)}: ${reason}`
  }
  const count = Number(saved[1] ?? 0)
  const pictures = count === 0 ? '' : count === 1 ? ' with 1 picture' : ` with ${count} pictures`
  const text = `Saved ${baseName(dest)}${pictures} - VeroDotto will use it instead of converting ${item.name}.`
  $.ui.toast(`Saved ${baseName(dest)}${pictures}`)
  return text
}

// --- pictures --------------------------------------------------------------------------

// One document again, with its pictures as files the markdown links (the row's + images,
// `/vero-dotto images <file>`): the row shows the new numbers, and the person's next
// prompt tells the model once. From here on, this conversation reads the document so.
async function addPictures($: EngineInterface, cfg: Config, path: string): Promise<{ isDone: boolean; text: string; toast: string }> {
  const name = baseName(path)
  const no = (text: string, toast = 'VeroDotto could not link the pictures') => ({ isDone: false, text, toast })
  if (await isIdle($)) return no('VeroDotto is paused for this session: resume with /vero-dotto on.')
  if (!hasPictureSupport(path)) return no(`${name}: VeroDotto links pictures of .docx .pptx .odt .odp .epub .xlsx .pdf only.`)
  if (!(await $.fs.exists(path).catch(() => false))) return no(`No such file: ${path}`)
  // a second press while the first conversion runs
  if (picturing.has(path)) return no(`${name}: its pictures are being linked already.`, '')
  picturing.add(path)
  const wasWanted = withImages.has(path)
  const outcome = await (async () => {
    const verdict = await verdictOf($, path)
    if (verdict === 'deny') return undefined
    // the one path every read takes: size limit, readiness, a markdown copy, the decision
    withImages.add(path)
    return outcomeOf($, cfg, path, verdict)
  })().finally(() => picturing.delete(path))
  if (outcome === undefined) return no(deniedText(name), DENIED_TOAST)
  const linked = outcome.kind === 'served' ? picturePaths(outcome.conv) : []
  if (linked.length === 0 && !wasWanted) withImages.delete(path)
  if (outcome.kind === 'sibling') return no(`${name} has a markdown copy next to it, ${name}.md: Claude reads that copy, so pictures are not added.`)
  if (outcome.kind === 'kept' && outcome.reason === 'too-large') return no(`${name} is over the ${formatMb(cfg.maxFileMb)} MB limit: VeroDotto reads it as it is.`)
  if (outcome.kind === 'kept' && (outcome.reason === 'preparing' || outcome.reason === 'not-ready')) return no('The converters are not ready yet: see /vero-dotto.')
  if (outcome.kind === 'kept' && outcome.reason === 'failed') return no(`Could not convert ${name} with its pictures.`)
  if (outcome.kind !== 'served') return no(`${name} with its pictures is read as it is, not as markdown.`)
  if (linked.length === 0) return no(`${name} has no pictures VeroDotto can link.`, 'VeroDotto found no pictures to link')
  imageNotes.set(path, picturesContext(path, linked.length))
  const item = itemOf(path, outcome)
  if (item) {
    const isShown = (await read($, view)).lastTurn.some(it => it.path === path)
    if (isShown) await update($, view, cur => ({ ...cur, lastTurn: cur.lastTurn.map(it => (it.path === path ? { ...item, ...(it.hasStaleCopy ? { hasStaleCopy: true } : {}), at: it.at, prompt: it.prompt } : it)) }))
    else await showInBand($, cfg, item)
  }
  await update($, view, cur => ({ ...cur, toldAbout: cur.toldAbout.filter(p => p !== path) }))
  const count = linked.length === 1 ? '1 picture' : `${linked.length} pictures`
  return { isDone: true, text: `${name}: ${count} linked. Claude is told with your next message.`, toast: '' }
}

// --- the command ---------------------------------------------------------------------

async function statusText($: EngineInterface, cfg: Config): Promise<string> {
  const v = await read($, view)
  const { ready } = await checkStatus($)
  const sizes = await script($, ['sizes']).then(
    out => Object.fromEntries(out.stdout.trim().split('\n').map(line => line.split('\t'))) as Record<string, string>,
    () => ({}) as Record<string, string>,
  )
  const where = await script($, ['where']).then(out => out.stdout.trim(), () => '?')
  const mb = (kb: string | undefined) => `${Math.round(Number(kb ?? 0) / 1024)} MB`
  const state = {
    yes: 'ready',
    preparing: 'preparing converters (one time)',
    failed: `setup failed: ${v.failReason || 'unknown reason'} - retry with /vero-dotto setup`,
    off: 'not set up (autoSetup is off) - run /vero-dotto setup',
    unknown: 'checking',
  }[v.ready]
  const lines = ['**VeroDotto** - *Read true. Spend less.*', `Status: ${state}`]
  if (v.isPaused) lines.push('_Paused for this session: documents are read as they are. Resume with /vero-dotto on._')
  let versions = ''
  try {
    const r = JSON.parse(ready) as { uv?: string; uvSource?: string; converters?: Record<string, string> }
    versions = [`uv ${r.uv ?? '?'} (${r.uvSource ?? '?'})`, ...Object.entries(r.converters ?? {}).map(([k, val]) => `${k} ${val}`)].join(', ')
  } catch {
    // no marker yet
  }
  if (versions) lines.push(`Versions: ${versions}`)
  lines.push(`Cache: ${where} - conversions ${mb(sizes.docs)} (${sizes.count ?? 0}), converters ${mb(sizes.toolchain)}`)
  lines.push(`Formats converted: ${CONVERTED.join(' ')}`)
  const changed = changedOptions(cfg)
  if (changed.length > 0) lines.push(`Options changed from defaults: ${changed.join(', ')}`)
  lines.push('', 'Commands: /vero-dotto on | off | stats | show <file> | save <file> | images <file> | setup | clean | purge')
  return lines.join('\n')
}

async function argPath($: EngineInterface, arg: string): Promise<string> {
  const [first] = findPaths(arg)
  return resolvePath(await $.session.root(), await homeOf($), first ?? arg.trim())
}

async function show($: EngineInterface, cfg: Config, arg: string): Promise<string> {
  if (arg.trim() === '') return 'Usage: /vero-dotto show <file>'
  const path = await argPath($, arg)
  if (!(await $.fs.exists(path).catch(() => false))) return `No such file: ${path}`
  const verdict = classify(path) === 'keep' ? undefined : await verdictOf($, path)
  if (verdict === 'deny') return deniedText(baseName(path))
  if (verdict === 'ask') return asksText(baseName(path))
  const outcome = await outcomeOf($, cfg, path, verdict)
  if (outcome.kind === 'pass') return `${baseName(path)} is not a format VeroDotto converts; Claude reads it as it is.`
  const sibling = await siblingOf($, path)
  const siblingLine = sibling
    ? `Sibling: ${baseName(sibling.md)} is used instead of converting${sibling.isStale ? ` (${WARN}the original is newer)` : ''}.`
    : 'Sibling: none (Save writes one).'
  if (outcome.kind === 'kept' && !outcome.conv) return `**${baseName(path)}**: ${bandLine([itemOf(path, outcome)!])}\n\n${siblingLine}`
  const conv = outcome.kind === 'sibling' ? await convert($, cfg, path).catch(() => undefined) : 'conv' in outcome ? outcome.conv : undefined
  if (!conv) return `**${baseName(path)}**\n\n${siblingLine}`
  const { meta } = conv
  const md = await $.fs.read(mdPathOf(conv.docDir)).catch(() => '')
  const head = md.split('\n').slice(0, SHOW_LINES).join('\n')
  const fence = fenceFor(head)
  const floor = meta.isLowerBound ? 'at least ' : ''
  return [
    `**${meta.source}** (${Math.round(meta.size / 1024)} KB, ${meta.converter}${meta.kind === 'summary' ? ', summary' : ''})`,
    `Markdown ≈ ${formatTokens(meta.mdTokens)} tokens; the original ≈ ${floor}${formatTokens(meta.origTokens)} ` +
      `(−${savingPercent(meta.mdTokens, meta.origTokens)}%, est.)`,
    `Lost: ${lostText(meta.lost)}`,
    `Decision: ${decide(meta, cfg.minSavingPercent).serve ? 'read as markdown' : 'kept as original'}`,
    siblingLine,
    '',
    `${fence}markdown\n${head}\n${fence}`,
  ].join('\n')
}

async function saveCommand($: EngineInterface, cfg: Config, arg: string): Promise<string> {
  // the path as typed: only a --force before or after it is taken off
  let typed = arg.trim()
  let isForced = false
  const lead = /^--force(?:\s+|$)/.exec(typed)
  if (lead) [typed, isForced] = [typed.slice(lead[0].length), true]
  const tail = /(?:^|\s+)--force$/.exec(typed)
  if (tail) [typed, isForced] = [typed.slice(0, tail.index), true]
  const path = await argPath($, typed)
  if (classify(path) !== 'convert') return `${baseName(path)} is not a format VeroDotto converts.`
  if (!(await $.fs.exists(path).catch(() => false))) return `No such file: ${path}`
  const v = await read($, view)
  const verdict = await verdictOf($, path)
  if (verdict === 'deny') return deniedText(baseName(path))
  if (verdict === 'ask') return asksText(baseName(path))
  if (v.ready !== 'yes') return 'The converters are not ready yet: see /vero-dotto.'
  // with its pictures where Claude reads it so
  const conv = await convert($, cfg, path, hasPictureSupport(path) && (cfg.images || withImages.has(path))).catch(() => undefined)
  if (!conv) return `Could not convert ${baseName(path)}.`
  const linked = conv.meta.images ? { linked: conv.meta.images.length } : {}
  const text = await save($, cfg, { name: baseName(path), path, state: 'converted', docDir: conv.docDir, ...linked }, isForced ? 'all' : '', true)
  if (/ exists?\.$/.test(text)) {
    await update($, view, cur => ({ ...cur, confirmingSave: '' }))
    return `${text} Overwrite ${text.endsWith(' exist.') ? 'them' : 'it'} with /vero-dotto save ${arg.trim()} --force`
  }
  return text
}

async function purge($: EngineInterface): Promise<string> {
  const where = (await script($, ['where'])).stdout.trim()
  const ready = await $.fs.read(`${where}/ready`).catch(() => '')
  if (!isCacheDir(where, await homeOf($), ready)) return `Refusing to delete ${where}: not a VeroDotto cache.`
  const out = await script($, ['purge'], 120_000)
  if (out.exitCode !== 0) return out.stdout.trim() || `Could not delete ${where}.`
  await patch($, { ready: 'off', lastTurn: [] })
  await $.store.set(SETUP_FAILURES_KEY, 0)
  return `Removed ${where}: every conversion and the converters. Set them up again with /vero-dotto setup.`
}

// --- hooks -------------------------------------------------------------------------------

export const register: Register = (on, options) => {
  const cfg = configOf(options)
  // The paths written in the last prompt, whose Read draws a row whatever bandForReads says.
  const written = new Set<string>()

  // The source check comes first: a stopped copy registers its command, says so once,
  // and does nothing else - no status call, no setup, no prune.
  // Each step fails quiet: the session starts whatever happens here.
  on('session.start', async ($, e, next) => {
    await update($, view, () => INITIAL).catch(() => undefined)
    await refreshSource($, true).catch(() => undefined)
    await $.command
      .register({
        name: 'vero-dotto',
        description: 'VeroDotto: documents as markdown (status, on, off, stats, show, save, images, setup, clean, purge)',
        argumentHint: '[on | off | stats | show <file> | save <file> | images <file> | setup | clean | purge]',
      })
      .catch(() => undefined)
    if (isStopped(await read($, view).catch(() => INITIAL))) return next(e)
    await startUp($, cfg).catch(() => undefined)
    void pruneCache($, cfg)

    return next(e)
  })

  // A /clear ends the conversation and goes on under a new session id with no
  // session.start: the band and what the model was told go with the old one.
  on('session.end', async ($, e, next) => {
    const done = await next(e)
    await update($, view, cur => ({ ...cur, lastTurn: [], confirmingSave: '', confirmingFill: '', toldAbout: [], session: EMPTY_STATS })).catch(() => undefined)
    isNoteSent = false
    skipNotified.clear()
    withImages.clear()
    imageNotes.clear()
    redirects.clear()
    refused.clear()
    serving.clear()
    pending.clear()
    written.clear()
    await patch($, { isPaused: false }).catch(() => undefined)

    return done
  })

  // The source is read again: a move or an uninstall mid-session is picked up here, with
  // no restart. A copy that just stopped being stopped prepares as a session start would.
  // Each step fails quiet: the turn starts whatever happens here.
  on('turn.start', async ($, e, next) => {
    const wasStopped = isStopped(await read($, view).catch(() => INITIAL))
    await refreshSource($, false).catch(() => undefined)
    const v = await read($, view).catch(() => INITIAL)
    if (isStopped(v)) return next(e)
    if (wasStopped) {
      await startUp($, cfg).catch(() => undefined)
      void pruneCache($, cfg)
      return next(e)
    }
    // another session's setup (the lock was taken) may have finished since
    if (!isSettingUp && v.ready === 'preparing') await prepare($, cfg).catch(() => false)
    else if (v.ready === 'unknown') await readyNow($, cfg).catch(() => undefined)
    return next(e)
  })

  // The main turn ended: its band stays on screen until the next prompt replaces it.
  on('turn.complete', async ($, e, next) => {
    const done = await next(e)
    if (e.agentId === undefined) await patch($, { isBandStale: true }).catch(() => undefined)

    return done
  }).catch(($, e, next) => next(e))

  // A new prompt: the band of a finished turn goes. Paths written as plain text get one line of context
  // each - never their content: a path in a prompt is not always meant to be read - and
  // their conversion starts in the background, so the Read that follows is instant.
  on('prompt.submit', async ($, e, next) => {
    const v = await read($, view)
    if (isStopped(v)) return next(e)
    await freshBand($, cfg)
    pending.clear()
    written.clear()
    if (e.command || v.isPaused || v.ready !== 'yes') return next(e)
    const root = await $.session.root()
    const home = await homeOf($)
    const mentioned = mentionsOf(e.text).map(m => resolvePath(root, home, m))
    const lines: string[] = []
    const seen: string[] = []
    const orgHooks: { hasHook?: boolean } = {}
    for (const shown of findPaths(e.text)) {
      if (seen.length >= MAX_PLAIN_PATHS) break
      const path = resolvePath(root, home, shown)
      if (classify(path) !== 'convert' || mentioned.includes(path) || seen.includes(path)) continue
      if (!(await $.fs.exists(path).catch(() => false))) continue
      // a file a Read could not open is not converted ahead of it
      const check = await $.tool.check({ tool: 'Read', input: { file_path: path } }).catch(() => ({ decision: 'ask' as const }))
      if (check.decision === 'deny') continue
      // a format Read refuses is not rewritten where the organization's hooks check Read
      if (await isOrgGated($, path, orgHooks)) continue
      seen.push(path)
      lines.push(plainPathContext(shown))
      written.add(path)
      // a file the rules ask about is converted at its Read, once the person has answered
      if (check.decision !== 'allow') continue
      await showInBand($, cfg, { name: baseName(path), path, state: 'pending' })
      const job = outcomeOf($, cfg, path, check.decision)
      pending.set(path, job)
      void job
        .then(async outcome => {
          const item = itemOf(path, outcome)
          if (item) await showInBand($, cfg, item)
        })
        .catch(() => update($, view, cur => ({ ...cur, lastTurn: cur.lastTurn.filter(it => it.path !== path) })))
        .catch(() => undefined)
    }
    // The note and the pictures lines ride the person's own prompt only - never a
    // notification, a peer's or a plugin's - taken out while it enters, put back if it
    // does not, so no other prompt carries them twice.
    const isOwn = e.isMeta !== true && OWN_ORIGINS.includes(e.origin?.kind)
    const isNoting = isOwn && !isNoteSent
    if (isNoting) isNoteSent = true
    // the pictures the person asked for since the last prompt: the model is told once
    const told = isOwn ? [...imageNotes] : []
    for (const [path] of told) imageNotes.delete(path)
    const putBack = () => {
      if (isNoting) isNoteSent = false
      for (const [path, line] of told) if (!imageNotes.has(path)) imageNotes.set(path, line)
    }
    lines.unshift(...(isNoting ? [systemNote()] : []), ...told.map(([, line]) => line))
    if (lines.length === 0) return next(e)
    const result = await next({ ...e, context: [...(e.context ?? []), ...lines] }).catch((err: unknown) => {
      putBack()
      throw err
    })
    if (result.drop !== undefined) putBack()

    return result
  }).catch(($, e, next) => next(e))

  // `@spec.docx`: converted before the model starts; the band says what it cost.
  on('prompt.mention', async ($, e, next) => {
    if (await isIdle($)) return next(e)
    await freshBand($, cfg)
    const outcome = await outcomeOf($, cfg, e.path)
    const item = itemOf(e.path, outcome)
    if (outcome.kind !== 'served' && outcome.kind !== 'sibling') {
      if (item) await showInBand($, cfg, item)
      await count($, outcome)
      return next(e)
    }
    const result = await next({ ...e, path: outcome.md })
    if (result.deny === undefined) recordServed(e.path, outcome)
    // the model holds this markdown already: the engine sent nothing again
    const isUnchanged = result.deny === undefined && result.type === 'already_read_file'
    if (item) await showInBand($, cfg, isUnchanged ? unchangedItem(e.path, outcome) : item)
    if (!isUnchanged) await count($, outcome)
    const context = contextOf(e.path, outcome)
    if (result.deny !== undefined || context === undefined) return result
    await update($, view, cur => ({ ...cur, toldAbout: [...cur.toldAbout.filter(p => p !== e.path), e.path] }))

    return { ...result, context: [...(result.context ?? []), context] }
  }).catch(($, e, next) => next(e))

  // The model's Read of a document. Two routes (rules.ts readRoute()):
  // `run` - pdf (not by pages), rtf, html, htm, eml, msg: passed on as it is, so every gate
  //   judges the Read of the original; the tool.run hook below answers it with the
  //   markdown. This hook only reports what was served.
  // `call` - the formats Read refuses before any gate (READ_REFUSED): rewritten here to the
  //   markdown, the only place left. The PreToolUse hooks beneath VeroDotto are handed the
  //   original (classic.PreToolUse below) and tool.check judges it from the original.
  on('tool.call', { tool: 'Read' }, async ($, e, next) => {
    if (e.tool !== 'Read' || next.origin.plugin === PLUGIN || (await isIdle($))) return next(e)
    const path = e.file_path
    const route = readRoute(path, e.pages)
    if (route === 'none') return next(e)
    const id = e.tool_use_id
    // a row for this file is already up (a path written in the prompt), or reads get one
    const isInBand = written.has(path) || (await read($, view)).lastTurn.some(it => it.path === path)
    try {
      if (route === 'run') {
        const result = await next(e)
        const done = serving.get(id)
        // refused before tool.run: what a prompt made of the file is refused with it
        if (done?.outcome === undefined && (result.deny !== undefined || result.isError)) await readOutcome($, cfg, path, 'deny')
        return done?.outcome === undefined ? result : await reportRead($, cfg, path, done.outcome, result, isInBand)
      }
      // the original's deny stands, and nothing is converted for it
      const verdict = await verdictOf($, path)
      if (verdict === 'deny') {
        await readOutcome($, cfg, path, verdict)
        return next(e)
      }
      const outcome: Outcome = (await isOrgGated($, path)) ? { kind: 'kept', reason: 'org-hooks' } : await readOutcome($, cfg, path, verdict)
      if (outcome.kind !== 'served' && outcome.kind !== 'sibling') return await reportRead($, cfg, path, outcome, await next(e), isInBand)
      track(id, { route: 'call', original: path, outcome, ...(await handedOf($, outcome)) })
      rewriting.add(id)
      const result = await next({ ...e, file_path: outcome.md })
      if (result.deny !== undefined || result.isError) markRefused(path, outcome)
      else recordServed(path, outcome)
      return await reportRead($, cfg, path, outcome, result, isInBand)
    } finally {
      serving.delete(id)
      rewriting.delete(id)
    }
  }).catch(($, e, next) => next(e))

  // Route `run`: the Read of the original was allowed by every gate - rules, PreToolUse
  // hooks, other plugins, the mode, the person - and is about to run. A document VeroDotto
  // converts is answered with its markdown, read through VeroDotto's own Read of the
  // cache file (Read's own numbering, offset and limit, size caps and "unchanged"); the
  // tool.check hook allows that one Read. Anything else - kept, failed, refused - is the
  // plain Read of the original.
  on('tool.run', { tool: 'Read' }, async ($, e, next) => {
    if (e.tool !== 'Read' || next.origin.plugin === PLUGIN || (await isIdle($))) return next(e)
    const path = e.file_path
    if (readRoute(path, e.pages) !== 'run') return next(e)
    const outcome = await readOutcome($, cfg, path, 'allow')
    track(e.tool_use_id, { route: 'run', original: path, outcome, ...(await handedOf($, outcome)) })
    if (outcome.kind !== 'served' && outcome.kind !== 'sibling') return next(e)
    // the rules on what is about to be read, and a doc.md still what its name says: the
    // engine binds VeroDotto's own Read by neither, so they are checked before it
    if ((await rulesDeny($, outcome.md)) || (outcome.kind === 'served' && (await servable($, outcome.md)) !== outcome.mdReal)) {
      track(e.tool_use_id, { route: 'run', original: path, outcome: { kind: 'kept', reason: 'failed' } })
      return next(e)
    }
    const handed = await $.tool.call({
      tool: 'Read',
      file_path: outcome.md,
      ...(e.offset !== undefined ? { offset: e.offset } : {}),
      ...(e.limit !== undefined ? { limit: e.limit } : {}),
      ...(e.allow_large !== undefined ? { allow_large: e.allow_large } : {}),
    })
    if (handed.deny !== undefined || handed.isError) {
      track(e.tool_use_id, { route: 'run', original: path, outcome: { kind: 'kept', reason: 'failed' } })
      return next(e)
    }
    recordServed(path, outcome)
    return { result: handed.result }
  }).catch(($, e, next) => next(e))

  // Route `call`: the PreToolUse hooks beneath VeroDotto - the person's settings hooks and
  // other plugins' - are handed the Read of the ORIGINAL, as if it had not been rewritten.
  // Their deny refuses the call with their reason; their question is kept for tool.check,
  // which asks it about the original. The input the call runs with stays the rewritten
  // one: the re-pointing is not passed on as an input change, and a hook that really
  // changes the input refuses the call - VeroDotto cannot honour a rewrite of a document.
  // A rewritten call whose entry is gone (a /clear mid-call, past the cap) cannot be handed
  // to them as its original, so it is refused.
  on('classic.PreToolUse', { tool: 'Read' }, async ($, e, next) => {
    if (e.tool !== 'Read') return next(e)
    const call = serving.get(e.tool_use_id)
    if (call?.route !== 'call' || call.handed === undefined || e.file_path !== call.handed) {
      return rewriting.has(e.tool_use_id) ? { deny: untrackedReason() } : next(e)
    }
    const pointed = { ...e, file_path: call.original }
    const said = await next(pointed)
    if (said.deny !== undefined) return said
    const { updatedInput, ...decision } = said
    const { tool: _tool, tool_use_id: _id, ...handedInput } = pointed
    if (updatedInput !== undefined && isOtherInput(updatedInput, handedInput)) return { deny: changedInputReason(call.original) }
    if (decision.ask !== undefined) call.hookAsk = decision.ask
    return decision
  }).catch(($, e, next) => {
    const call = serving.get(e.tool_use_id)
    if (call?.route === 'call') return { deny: unhookedReason(call.original) }
    return rewriting.has(e.tool_use_id) ? { deny: untrackedReason() } : next(e)
  })

  // Every Read's permission decision passes here (judgeRead()): VeroDotto's own Read of its
  // conversion, the model's Read it rewrote, and any Read of a cache path by anyone - the
  // model, another plugin, after a /clear, while this copy is stopped.
  on('tool.check', { tool: 'Read' }, async ($, e, next) => {
    const asked = (e.input as { file_path?: unknown }).file_path
    if (typeof asked !== 'string') return next(e)
    // the tool.run hook's question about its own Read to come (rulesDeny()): the engine's verdict
    if (next.origin.plugin === PLUGIN && e.tool_use_id === undefined && probing.has(asked)) return next(e)
    const isOwn = next.origin.plugin === PLUGIN && e.tool_use_id !== undefined
    return (await judgeRead($, asked, e.tool_use_id, isOwn, () => next(e))) ?? next(e)
  }).catch(($, e, next) => {
    const asked = (e.input as { file_path?: unknown }).file_path
    if (typeof asked !== 'string' || !isInDocs([asked])) return next(e)
    return { decision: 'ask' as const, reason: unknownReason(asked) }
  })

  // The other file tools, by name, whatever this build has: a search, listing, edit or write
  // that reaches VeroDotto's docs/ asks, unless the engine denies it. Bash is the engine's
  // own permission.
  on('tool.check', { tool: ['Grep', 'Glob', 'Edit', 'Write', 'NotebookEdit'] }, async ($, e, next) => {
    const reached = await docsTarget($, e.tool, e.input)
    if (reached === undefined) return next(e)
    const beneath = await next(e)
    return beneath.decision === 'deny' ? beneath : { decision: 'ask' as const, reason: unknownReason(reached) }
  }).catch(($, e, next) => next(e))

  // A shell command that parses a document by hand runs unchanged; afterwards the model
  // is told, once per file, that Read gives clean markdown. Never blocks or rewrites: it
  // may need the raw file (images, formulas).
  on('tool.call', { tool: 'Bash' }, async ($, e, next) => {
    const result = await next(e)
    if (e.tool !== 'Bash' || result.deny !== undefined) return result
    const v = await read($, view)
    if (isStopped(v) || v.isPaused || v.ready !== 'yes' || !isParserCommand(e.command)) return result
    const root = await $.session.root()
    const home = await homeOf($)
    const notes: string[] = []
    const told: string[] = []
    for (const written of findPaths(e.command)) {
      const path = resolvePath(root, home, written)
      if (classify(path) !== 'convert' || v.toldAbout.includes(path) || told.includes(path)) continue
      if (!(await $.fs.exists(path).catch(() => false))) continue
      told.push(path)
      notes.push(bashNudge(written))
    }
    if (notes.length === 0) return result
    await update($, view, cur => ({ ...cur, toldAbout: [...cur.toldAbout, ...told] }))

    return { ...result, context: [...(result.context ?? []), ...notes] }
  }).catch(($, e, next) => next(e))

  on('command.run', { command: 'vero-dotto' }, async ($, e) => {
    const trimmed = e.args.trim()
    const [sub = ''] = trimmed.split(/\s+/)
    const arg = trimmed.slice(sub.length).trim()
    const current = await read($, view)
    if (isStopped(current)) return { text: stoppedText(current) }
    if (sub === 'off') {
      await patch($, { isPaused: true, lastTurn: [], confirmingSave: '' })
      return { text: 'VeroDotto is paused for this session: documents are read as they are. Resume with /vero-dotto on.' }
    }
    if (sub === 'on') {
      await patch($, { isPaused: false })
      return { text: 'VeroDotto is on again: documents are read as markdown.' }
    }
    if (sub === '') return { text: await statusText($, cfg) }
    if (sub === 'stats') {
      const v = await read($, view)
      const all = ((await $.store.get(ALL_TIME_KEY)) as Stats | undefined) ?? EMPTY_STATS
      return { text: [statsText('This session', v.session), statsText('All time', { ...EMPTY_STATS, ...all })].join('\n\n') }
    }
    // what shows a document, writes, downloads or deletes runs only when the person typed it
    if (PERSON_ONLY.includes(sub) && !OWN_ORIGINS.includes(e.origin?.kind)) return { text: `/vero-dotto ${sub} runs only when you type it.` }
    // the head of a document is for the person's eyes: it goes in no request
    if (sub === 'show') return { text: await show($, cfg, arg), isTextDisplayOnly: true as const }
    if (sub === 'save') return { text: await saveCommand($, cfg, arg) }
    if (sub === 'images') {
      if (arg === '') return { text: 'Usage: /vero-dotto images <file>' }
      return { text: (await addPictures($, cfg, await argPath($, arg))).text }
    }
    if (sub === 'setup') {
      await $.store.set(SETUP_FAILURES_KEY, 0)
      return { text: await setup($, true) }
    }
    if (sub === 'clean') {
      const out = await script($, ['clean'], 120_000).catch(() => undefined)
      return { text: out?.exitCode === 0 ? `Conversions ${out.stdout.trim()}; the converters are kept.` : 'Could not clean the cache.' }
    }
    if (sub === 'purge') return { text: await purge($) }
    return { text: `Unknown: ${sub}. Use /vero-dotto, on, off, stats, show <file>, save <file>, images <file>, setup, clean or purge.` }
  }).catch(() => ({ text: TOAST.error }))

  // The band above the prompt: while setup runs, its progress; after a prompt that named
  // documents, the saving, what was lost, Save markdown next to original (or Update <name>.md
  // where a hand-kept copy is older than its original), and ×; while paused, a reminder with Resume. Other plugins share
  // the band: what the ones beneath draw (VeroDiff's row, say) stays, under these rows,
  // so no plugin hides another's. Keys carry `vd-`, unique beside theirs. Out of the way
  // of a survey; nothing of its own when there is nothing to show.
  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const v = await read($, view)
    if (e.props.hasSurvey) return next(e)
    const { Box, Text, Button } = $.ui.resolve(e)
    const rows = []
    if (isStopped(v)) {
      // stopped: the row that moves this copy, every session, with no way to close it
      const marketplace = v.source.kind === 'foreign' ? v.source.marketplace : ''
      const legacy = v.legacy
      const fills: { key: string; label: string; cmd: string }[] = legacy
        ? removeSteps(PLUGIN, legacy).map((cmd, i) => ({ key: `vd-move:remove-${i + 1}`, label: REMOVE_LABELS[i] ?? cmd, cmd }))
        : moveSteps(PLUGIN, marketplace).map((cmd, i) => ({ key: `vd-move:${i + 1}`, label: MOVE_LABELS[i] ?? cmd, cmd }))
      rows.push(
        <Box key="vd-stopped" flexDirection="column">
          <Text color="yellow">{legacy ? legacyBand(DISPLAY, legacy) : stoppedBand(DISPLAY, marketplace)}</Text>
          <Box flexDirection="row" gap={1}>
            {v.confirmingFill === '' &&
              fills.map(f => (
                <Button key={f.key} onPress={pressed($, () => fillCommand($, f.cmd, false))}>
                  {f.label}
                </Button>
              ))}
            {v.confirmingFill !== '' && <Text>{REPLACE_QUESTION}</Text>}
            {v.confirmingFill !== '' && (
              <Button key="vd-move:replace" onPress={pressed($, () => fillCommand($, v.confirmingFill, true))}>
                {REPLACE_YES}
              </Button>
            )}
            {v.confirmingFill !== '' && (
              <Button key="vd-move:cancel" onPress={pressed($, () => patch($, { confirmingFill: '' }))}>
                {REPLACE_NO}
              </Button>
            )}
            <Text dimColor>{RESTART_NOTE}</Text>
          </Box>
        </Box>,
      )
    } else if (v.isPaused) {
      // a pause is easy to forget: the row says so and offers the way back
      rows.push(
        <Box key="vd-paused" flexDirection="row" gap={1}>
          <Text dimColor>VeroDotto</Text>
          <Text dimColor>{PAUSE}paused for this session: documents are read as they are</Text>
          <Button key="vd-resume" dimColor onPress={pressed($, () => patch($, { isPaused: false }))}>
            Resume
          </Button>
        </Box>,
      )
    } else {
      // while setup runs: its step and time; after it failed: why, with Retry, until closed
      if (v.ready === 'preparing') {
        rows.push(
          <Box key="vd-setup" flexDirection="row" gap={1}>
            <Text dimColor>VeroDotto</Text>
            <Text dimColor>{setupLine(v.setupStep, v.setupElapsed)}</Text>
          </Box>,
        )
      } else if (v.ready === 'failed' && !v.isSetupNoteHidden) {
        rows.push(
          <Box key="vd-setup-failed" flexDirection="row" gap={1}>
            <Text dimColor>VeroDotto</Text>
            <Text color="yellow">
              {WARN}setup failed: {v.failReason}
            </Text>
            <Button key="vd-retry-setup" onPress={pressed($, () => setup($, true))}>
              Retry
            </Button>
            <Button key="vd-hide-setup" plain dimColor role="dismiss" onPress={pressed($, () => patch($, { isSetupNoteHidden: true }))}>
              {'\u00d7'}
            </Button>
          </Box>,
        )
      }
      if (v.lastTurn.length > 0) {
        const one = saveable(v.lastTurn)
        const pictured = withPictures(v.lastTurn, cfg.images)
        const isConfirming = one !== undefined && v.confirmingSave === one.path
        rows.push(
          <Box key="vd-files" flexDirection="row" gap={1}>
            <Text dimColor>VeroDotto</Text>
            <Text>{bandLine(v.lastTurn)}</Text>
            {pictured && (
              <Button key="vd-images" dimColor onPress={pressed($, () => addPictures($, cfg, pictured.path).then(said => said.isDone || said.toast === '' || $.ui.toast(said.toast)))}>
                + images
              </Button>
            )}
            {one && !isConfirming && (
              <Button key="vd-save" dimColor onPress={pressed($, () => save($, cfg, one, ''))}>
                {one.hasStaleCopy ? `Update ${one.name}.md` : 'Save markdown next to original'}
              </Button>
            )}
            {one && isConfirming && <Text>{v.confirmingSaveOf === 'both' ? `Overwrite ${one.name}.md and its pictures?` : v.confirmingSaveOf === 'images' ? `Overwrite the pictures in ${one.name}.images?` : `Overwrite ${one.name}.md?`}</Text>}
            {one && isConfirming && (
              <Button key="vd-save-yes" onPress={pressed($, () => save($, cfg, one, v.confirmingSaveOf ?? 'md'))}>
                Yes
              </Button>
            )}
            {one && isConfirming && (
              <Button key="vd-save-no" onPress={pressed($, () => update($, view, cur => ({ ...cur, confirmingSave: '' })))}>
                No
              </Button>
            )}
            <Button
              key="vd-hide-band"
              plain
              dimColor
              role="dismiss"
              onPress={pressed($, () => update($, view, cur => ({ ...cur, lastTurn: [], confirmingSave: '' })))}
            >
              {'\u00d7'}
            </Button>
          </Box>,
        )
      }
    }
    if (rows.length === 0) return next(e)
    const below = await next(e)

    return (
      <Box flexDirection="column">
        {rows}
        {below}
      </Box>
    )
  }).catch(($, e, next) => next(e))
}
