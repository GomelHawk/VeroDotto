import { describe, expect, test } from 'claude-code/testing'

import type { BandDraft, Meta } from '../types'
import {
  CONVERTED,
  READ_REFUSED,
  addRead,
  askReason,
  asksText,
  bandLine,
  baseName,
  classify,
  configOf,
  convertedContext,
  decide,
  decideHanded,
  deniedText,
  EMPTY_STATS,
  estimateTokens,
  fenceFor,
  findPaths,
  formatTokens,
  globRoot,
  hasPictureSupport,
  hasReadHook,
  isCacheDir,
  isDefaultDocs,
  isOtherInput,
  isPageRead,
  isParserCommand,
  isWithin,
  mentionsOf,
  parseConverted,
  picturePaths,
  picturesContext,
  quoted,
  readRoute,
  refusedReason,
  remember,
  resolvePath,
  retryAfterMs,
  saveable,
  shortLost,
  savingPercent,
  systemNote,
  unknownReason,
  untrackedReason,
  withPictures,
} from '../hooks/rules'
import type { Handed, HandedInput } from '../hooks/rules'

const META: Meta = {
  source: 'spec.docx',
  ext: '.docx',
  size: 31000,
  mdChars: 16800,
  mdTokens: 4200,
  origTokens: 31000,
  isLowerBound: true,
  lost: ['2 images'],
  converter: 'mammoth 1.13.0',
  kind: 'full',
  convertedAt: '2026-10-14T00:00:00Z',
}

describe('classify', () => {
  for (const ext of CONVERTED) {
    test(`${ext} is converted`, () => {
      expect(classify(`/x/file${ext}`)).toBe('convert')
      expect(classify(`/x/FILE${ext.toUpperCase()}`)).toBe('convert')
    })
  }
  for (const name of ['a.md', 'a.txt', 'a.csv', 'a.json', 'a.xml', 'a.yaml', 'a.ts', 'a.png', 'a.jpg', 'a.zip', 'a.mp3', 'a.mp4', 'Makefile', '.docx']) {
    test(`${name} is kept`, () => expect(classify(name)).toBe('keep'))
  }
  test('.doc is kept, with its own reason', () => expect(classify('old.DOC')).toBe('doc'))
  test('a PDF read by pages is a page read; other reads are not', () => {
    expect(isPageRead('a.pdf', '1-5')).toBe(true)
    expect(isPageRead('a.pdf', undefined)).toBe(false)
    expect(isPageRead('a.docx', '1-5')).toBe(false)
  })
})

describe('decide', () => {
  test('a good saving is served', () => expect(decide(META, 10)).toEqual({ serve: true }))
  test('at the threshold it is served, just below it is kept', () => {
    expect(decide({ ...META, mdTokens: 90, origTokens: 100 }, 10)).toEqual({ serve: true })
    expect(decide({ ...META, mdTokens: 91, origTokens: 100 }, 10)).toEqual({ serve: false, reason: 'small-saving' })
  })
  test('a scan is kept whatever the numbers', () => {
    expect(decide({ ...META, keep: 'little-text' }, 0)).toEqual({ serve: false, reason: 'little-text' })
  })
  test('an empty conversion is kept', () => expect(decide({ ...META, keep: 'empty' }, 0)).toEqual({ serve: false, reason: 'empty' }))
  test('a zip too large when unpacked is kept', () => {
    expect(decide({ ...META, keep: 'too-large-unpacked' }, 0)).toEqual({ serve: false, reason: 'too-large-unpacked' })
    expect(bandLine([{ name: 'bomb.docx', path: '/p/bomb.docx', state: 'kept', reason: 'too-large-unpacked' }])).toBe(
      'bomb.docx skipped: too large when unpacked (over 1 GB)',
    )
  })
  test('a summary is served even with a small saving', () => {
    expect(decide({ ...META, kind: 'summary', mdTokens: 99, origTokens: 100 }, 10)).toEqual({ serve: true })
  })
})

describe('estimates', () => {
  test('Latin text is 4 characters a token', () => expect(estimateTokens('a'.repeat(400))).toBe(100))
  test('Cyrillic text is 3 characters a token', () => expect(estimateTokens('я'.repeat(300))).toBe(100))
  test('mostly Latin with a little Cyrillic stays at 4', () => expect(estimateTokens('a'.repeat(80) + 'я'.repeat(20))).toBe(25))
  test('empty is nothing', () => expect(estimateTokens('')).toBe(0))
  test('the saving is a whole percent, never negative', () => {
    expect(savingPercent(4200, 31000)).toBe(86)
    expect(savingPercent(1, 3)).toBe(67)
    expect(savingPercent(120, 100)).toBe(0)
    expect(savingPercent(5, 0)).toBe(0)
  })
  test('token counts read short', () => {
    expect(formatTokens(850)).toBe('850')
    expect(formatTokens(4200)).toBe('4.2k')
    expect(formatTokens(4000)).toBe('4k')
    expect(formatTokens(31000)).toBe('31k')
    expect(formatTokens(1_250_000)).toBe('1.3M')
  })
})

describe('the band', () => {
  const converted: BandDraft = {
    name: 'spec.docx',
    path: '/p/spec.docx',
    state: 'converted',
    mdTokens: 4200,
    origTokens: 31000,
    saving: 86,
    lost: ['2 images'],
    docDir: '/c/docs/k',
  }
  test('one file', () => {
    expect(bandLine([converted])).toBe('spec.docx \u2192 markdown \u00b7 \u2248 4.2k vs 31k tokens (\u221286%) \u00b7 lost: 2 images')
  })
  test('a fresh conversion read in place of an older copy says so', () => {
    expect(bandLine([{ ...converted, hasStaleCopy: true }])).toBe(
      'spec.docx \u2192 markdown \u00b7 \u2248 4.2k vs 31k tokens (\u221286%) \u00b7 lost: 2 images \u00b7 \u26a0  spec.docx.md older, not used',
    )
  })
  test('one file with nothing lost says nothing of losses', () => {
    expect(bandLine([{ ...converted, lost: [] }]).includes('lost:')).toBe(false)
  })
  test('several files total up, and a kept one is named', () => {
    const other = { ...converted, name: 'b.xlsx', path: '/p/b.xlsx', mdTokens: 6800, origTokens: 37000 }
    const kept: BandDraft = { name: 'report.pdf', path: '/p/report.pdf', state: 'kept', reason: 'little-text' }
    expect(bandLine([converted, other, kept])).toBe(
      '2 files \u2192 markdown \u00b7 \u2248 11k vs 68k tokens (\u221284%) \u00b7 report.pdf kept as is: scan or drawings',
    )
  })
  test('kept for a small saving says how small', () => {
    expect(bandLine([{ name: 'notes.odt', path: '/p/notes.odt', state: 'kept', reason: 'small-saving', saving: 8 }])).toBe(
      'notes.odt kept as is (saving only \u2248 8%)',
    )
  })
  test('a stale sibling is flagged', () => {
    expect(bandLine([{ name: 'spec.docx', path: '/p/spec.docx', state: 'sibling', isStale: true }])).toBe(
      'spec.docx \u2192 your spec.docx.md \u00b7 \u26a0  original changed since',
    )
  })
  test('a .doc says to save as .docx', () => {
    expect(bandLine([{ name: 'old.doc', path: '/p/old.doc', state: 'kept', reason: 'doc' }]).includes('save as .docx')).toBe(true)
  })
  test('a file over the size limit says so, with both sizes', () => {
    expect(bandLine([{ name: 'big.pdf', path: '/p/big.pdf', state: 'kept', reason: 'too-large', sizeMb: 152.4, limitMb: 100 }])).toBe(
      'big.pdf skipped: 152 MB > 100 MB limit',
    )
    expect(bandLine([{ name: 'a.docx', path: '/p/a.docx', state: 'kept', reason: 'too-large', sizeMb: 12.34, limitMb: 10 }])).toBe(
      'a.docx skipped: 12.3 MB > 10 MB limit',
    )
  })
  test('losses read short in the band; the note keeps the detail', () => {
    expect(shortLost('1 formula with no saved result (formula shown)')).toBe('1 formula')
    expect(shortLost('2 formulas (values kept)')).toBe('2 formulas')
    expect(shortLost('1 attachment (name kept)')).toBe('1 attachment')
    expect(shortLost('rows past the first 20 of each sheet (9981 rows; summary only)')).toBe('rows (summary)')
    expect(shortLost('3 images')).toBe('3 images')
  })
  test('a file Claude already holds', () => {
    expect(bandLine([{ name: 'a.xlsx', path: '/p/a.xlsx', state: 'unchanged' }])).toBe('a.xlsx already read, nothing sent')
  })
  test('converters still preparing', () => {
    expect(bandLine([{ name: 'a.docx', path: '/p/a.docx', state: 'kept', reason: 'preparing' }])).toBe(
      'a.docx read as is: converters preparing',
    )
  })
  test('Save is offered for one converted file only', () => {
    expect(saveable([converted])?.path).toBe('/p/spec.docx')
    expect(saveable([converted, { ...converted, path: '/p/b.docx' }])).toBeUndefined()
    expect(saveable([{ ...converted, isSaved: true }])).toBeUndefined()
    expect(saveable([{ ...converted, state: 'kept' }])).toBeUndefined()
    expect(saveable([{ ...converted, state: 'unchanged' }])?.path).toBe('/p/spec.docx')
    // a hand-kept copy that was read is no conversion to save, stale or not
    const sibling: BandDraft = { name: 'spec.docx', path: '/p/spec.docx', state: 'sibling' }
    expect(saveable([{ ...sibling, isStale: true }])).toBeUndefined()
    expect(saveable([sibling])).toBeUndefined()
  })
})

describe('what the model reads', () => {
  test('the system note lists exactly the converted formats', () => {
    const note = systemNote()
    for (const ext of CONVERTED.filter(e => e !== '.htm')) expect(note.includes(ext)).toBe(true)
    expect(note.includes('.doc ')).toBe(false)
    expect(note.split(/\s+/).length < 80).toBe(true)
  })
  test('the context names the original, the converter and the losses', () => {
    expect(convertedContext('/p/spec.docx', META)).toBe(
      '"/p/spec.docx" was converted to markdown by VeroDotto (mammoth 1.13.0); what you read is that markdown, from the VeroDotto cache. Lost: 2 images. The original is at "/p/spec.docx" if you need what was lost.',
    )
  })
  test('it never claims nothing was lost', () => {
    expect(convertedContext('/p/a.docx', { ...META, lost: [] }).includes('none detected beyond formatting and layout')).toBe(true)
  })
  test('a parser command is told apart from a listing', () => {
    expect(isParserCommand('unzip -p docs/spec.docx word/document.xml')).toBe(true)
    expect(isParserCommand('python3 -c "import docx" && echo')).toBe(true)
    expect(isParserCommand('/usr/bin/pdftotext a.pdf -')).toBe(true)
    expect(isParserCommand('ls -la spec.docx')).toBe(false)
    expect(isParserCommand('cp spec.docx /tmp')).toBe(false)
  })
})

describe('parseConverted', () => {
  test('reads the folder, cached or new, and the meta', () => {
    const out = `/c/docs/abc\tcached\n${JSON.stringify(META)}\n`
    expect(parseConverted(out)).toEqual({ docDir: '/c/docs/abc', isCached: true, meta: META })
  })
  test('anything else is no conversion', () => {
    expect(parseConverted('')).toBeUndefined()
    expect(parseConverted('/c/docs/abc\tnew\nnot json')).toBeUndefined()
    expect(parseConverted('/c/docs/abc\tmaybe\n{}')).toBeUndefined()
  })
})

describe('options', () => {
  test('defaults as the owner settled them', () => {
    expect(configOf({})).toEqual({
      autoSetup: true,
      minSavingPercent: 10,
      maxFileMb: 100,
      maxSheetCells: 5000,
      maxSheetRows: 20,
      maxTokens: 50000,
      bandForReads: true,
      bandSeconds: 120,
      cacheDays: 10,
      cacheMaxMb: 100,
      convertTimeoutSec: 100,
      images: true,
    })
  })
  test('a value out of range falls back to its default', () => {
    expect(configOf({ minSavingPercent: 140, convertTimeoutSec: 0, autoSetup: 'yes' }).minSavingPercent).toBe(10)
    expect(configOf({ convertTimeoutSec: 0 }).convertTimeoutSec).toBe(100)
    expect(configOf({ autoSetup: 'no' }).autoSetup).toBe(true)
    expect(configOf({ autoSetup: false }).autoSetup).toBe(false)
    expect(configOf({ images: 'yes' }).images).toBe(true)
    expect(configOf({ images: false }).images).toBe(false)
  })
})

describe('pictures', () => {
  const converted: BandDraft = { name: 'spec.docx', path: '/p/spec.docx', state: 'converted', mdTokens: 4200, origTokens: 31000, lost: [], docDir: '/c/docs/k', pictures: 3 }
  test('formats whose pictures can be linked', () => {
    for (const name of ['a.docx', 'a.PPTX', 'a.odt', 'a.odp', 'a.epub', 'a.xlsx', 'a.pdf']) expect(hasPictureSupport(name)).toBe(true)
    for (const name of ['a.html', 'a.htm', 'a.eml', 'a.msg', 'a.rtf', 'a.xls', 'a.ods', 'a.doc', 'a.png']) expect(hasPictureSupport(name)).toBe(false)
  })
  test('+ images is offered for one served file with pictures, read without them, with the option off', () => {
    expect(withPictures([converted], false)?.path).toBe('/p/spec.docx')
    expect(withPictures([converted], true)).toBeUndefined()
    expect(withPictures([{ ...converted, pictures: 0 }], false)).toBeUndefined()
    expect(withPictures([{ ...converted, pictures: undefined }], false)).toBeUndefined()
    expect(withPictures([{ ...converted, linked: 3 }], false)).toBeUndefined()
    expect(withPictures([{ ...converted, linked: 0 }], false)).toBeUndefined()
    expect(withPictures([{ ...converted, state: 'kept' }], false)).toBeUndefined()
    expect(withPictures([converted, { ...converted, path: '/p/b.docx' }], false)).toBeUndefined()
    expect(withPictures([{ ...converted, name: 'a.html', path: '/p/a.html' }], false)).toBeUndefined()
  })
  test('the paths of the pictures are exactly the names the converter generates', () => {
    const conv = {
      docDir: '/c/docs/k',
      isCached: false,
      meta: { ...META, images: ['image-001.png', 'image-002.jpg', 'image-003.gif', 'image-004.webp', '../x.png', 'image-5.png', 'image-006.svg', 'doc.md'] },
    }
    expect(picturePaths(conv)).toEqual([
      '/c/docs/k/images/image-001.png',
      '/c/docs/k/images/image-002.jpg',
      '/c/docs/k/images/image-003.gif',
      '/c/docs/k/images/image-004.webp',
    ])
    expect(picturePaths({ ...conv, meta: META })).toEqual([])
  })
  test('the row says how many are linked; the numbers are the linked variant\'s', () => {
    expect(bandLine([{ ...converted, linked: 2, mdTokens: 4300 }])).toBe('spec.docx \u2192 markdown \u00b7 \u2248 4.3k vs 31k tokens (\u221286%) \u00b7 2 pictures linked')
    expect(bandLine([{ ...converted, linked: 1 }]).includes('1 picture linked')).toBe(true)
    expect(bandLine([converted]).includes('linked')).toBe(false)
  })
  test('the line for the model names the file, quoted, and the count', () => {
    expect(picturesContext('/p/spec.docx', 2)).toBe(
      '"/p/spec.docx" now has its pictures linked: Read it again for markdown that links 2 pictures as files where they stand; open a picture with Read only when you need it.',
    )
  })
})

describe('stats', () => {
  test('a read adds up per format', () => {
    const one = addRead(EMPTY_STATS, '.docx', 100, true)
    const two = addRead(one, '.docx', 50, false)
    expect(two).toEqual({ conversions: 1, reads: 2, saved: 150, kept: 0, byFormat: { '.docx': { reads: 2, saved: 150 } } })
  })
})

describe('safety', () => {
  test('purge takes only a verodotto folder', () => {
    expect(isCacheDir('/home/me/.cache/verodotto', '/home/me')).toBe(true)
    expect(isCacheDir('C:\\Users\\me\\.cache\\verodotto', 'C:\\Users\\me')).toBe(true)
    expect(isCacheDir('/', '/home/me')).toBe(false)
    expect(isCacheDir('/home/me', '/home/me')).toBe(false)
    expect(isCacheDir('', '/home/me')).toBe(false)
    expect(isCacheDir('verodotto', '/home/me')).toBe(false)
    expect(isCacheDir('/home/me/.cache', '/home/me')).toBe(false)
  })
  test('another folder only with the ready marker setup writes', () => {
    const marker = '{"expect":"0123456789abcdef","uv":"0.12.24","uvSource":"bundled","converters":{}}\n'
    expect(isCacheDir('/work/vd', '/home/me', marker)).toBe(true)
    expect(isCacheDir('/work/tools', '/home/me', '# a ready list\n')).toBe(false)
    expect(isCacheDir('/home/me', '/home/me', marker)).toBe(false)
    expect(isCacheDir('/', '/home/me', marker)).toBe(false)
  })
  test('a fence is longer than any run inside', () => {
    expect(fenceFor('plain')).toBe('```')
    expect(fenceFor('has ``` inside')).toBe('````')
    expect(fenceFor('has ````` inside')).toBe('``````')
  })
})

describe('setup', () => {
  test('setup retries after 1 h, 6 h, then a day', () => {
    expect(retryAfterMs(0)).toBe(0)
    expect(retryAfterMs(1)).toBe(3_600_000)
    expect(retryAfterMs(2)).toBe(21_600_000)
    expect(retryAfterMs(5)).toBe(86_400_000)
  })
})

describe('paths', () => {
  test('resolved against the session folder, the home folder, or as written', () => {
    expect(resolvePath('/repo', '/home/me', 'docs/spec.docx')).toBe('/repo/docs/spec.docx')
    expect(resolvePath('/repo', '/home/me', './a.docx')).toBe('/repo/a.docx')
    expect(resolvePath('/repo/sub', '/home/me', '../a.docx')).toBe('/repo/a.docx')
    expect(resolvePath('/repo', '/home/me', '~/x.pdf')).toBe('/home/me/x.pdf')
    expect(resolvePath('/repo', '/home/me', '/abs/a.pdf')).toBe('/abs/a.pdf')
    expect(resolvePath('C:\\repo', 'C:\\Users\\me', 'docs\\a.docx')).toBe('C:\\repo\\docs\\a.docx')
    expect(resolvePath('C:\\repo', 'C:\\Users\\me', 'D:/x/a.docx')).toBe('D:\\x\\a.docx')
  })
  test('a Windows path in a POSIX session is read under the drive mount, as WSL has it', () => {
    expect(resolvePath('/repo', '/home/me', 'C:/x/a.docx')).toBe('/mnt/c/x/a.docx')
    expect(resolvePath('/repo', '/home/me', 'C:\\Users\\dmitr\\OneDrive\\Документы\\Cirrus\\NIS-935.docx')).toBe(
      '/mnt/c/Users/dmitr/OneDrive/Документы/Cirrus/NIS-935.docx',
    )
    expect(resolvePath('/home/me/work', '/home/me', 'd:\\a\\..\\b\\spec.pdf')).toBe('/mnt/d/b/spec.pdf')
    expect(resolvePath('/repo', '/home/me', '\\\\server\\share\\a.docx')).toBe('\\\\server\\share\\a.docx')
  })
  test('mentions are read as typed after the @', () => {
    expect(mentionsOf('read @docs/spec.docx and @"my file.pdf" and @a.docx#L10-20')).toEqual(['docs/spec.docx', 'my file.pdf', 'a.docx'])
    expect(mentionsOf('mail me at a@b.docx')).toEqual([])
  })
})

// findPaths: every form the plan names, each rejection, and the awkward names.
const FOUND: [string, string, string[]][] = [
  ['a bare relative path', 'please use docs/spec.docx now', ['docs/spec.docx']],
  ['a bare name', 'summarise spec.docx', ['spec.docx']],
  ['a dot-relative path', 'open ./a.docx', ['./a.docx']],
  ['a parent-relative path', 'open ../a.docx', ['../a.docx']],
  ['an absolute path', 'see /x/a.pdf', ['/x/a.pdf']],
  ['a home path', 'see ~/a.xlsx', ['~/a.xlsx']],
  ['a Windows path', 'see C:\\x\\a.docx', ['C:\\x\\a.docx']],
  ['a Windows path with forward slashes', 'see C:/x/a.docx', ['C:/x/a.docx']],
  ['a UNC path', 'see \\\\server\\share\\a.docx', ['\\\\server\\share\\a.docx']],
  ['a file URI', 'see file:///home/me/a%20b.pdf', ['/home/me/a b.pdf']],
  ['a Windows file URI', 'see file:///C:/x/a.docx', ['C:/x/a.docx']],
  ['double quotes with a space', 'open "my docs/spec v2.docx" please', ['my docs/spec v2.docx']],
  ['single quotes with a space', "open 'my spec.docx' please", ['my spec.docx']],
  ['backticks', 'open `docs/a b.pptx`', ['docs/a b.pptx']],
  ['guillemets', 'открой «отчёт за год.docx»', ['отчёт за год.docx']],
  ['a trailing comma', 'read spec.docx, then stop', ['spec.docx']],
  ['a trailing full stop', 'read spec.docx.', ['spec.docx']],
  ['parentheses', 'the spec (spec.docx) says', ['spec.docx']],
  ['a question mark', 'what is in book.xlsx?', ['book.xlsx']],
  ['a Markdown link', 'see [the spec](docs/a.pdf) here', ['docs/a.pdf']],
  ['a Markdown link with a title', 'see [x](docs/a.pdf "title")', ['docs/a.pdf']],
  ['a Cyrillic name', 'прочитай документы/отчёт.docx', ['документы/отчёт.docx']],
  ['upper-case extension', 'read REPORT.PDF', ['REPORT.PDF']],
  ['a version-like name, kept for the existence check', 'see v1.2.pdf', ['v1.2.pdf']],
  ['several, in order, once each', 'a.docx b.xlsx a.docx c.pptx', ['a.docx', 'b.xlsx', 'c.pptx']],
  ['every converted format', 'a.odt b.ods c.odp d.rtf e.epub f.html g.htm h.msg i.eml j.xls', ['a.odt', 'b.ods', 'c.odp', 'd.rtf', 'e.epub', 'f.html', 'g.htm', 'h.msg', 'i.eml', 'j.xls']],
  ['an apostrophe does not open a quote', "don't touch spec.docx", ['spec.docx']],
  ['a path after a colon', 'source:docs/a.docx', ['source:docs/a.docx']],
  ['a quoted path after text', 'compare "a.docx" with "b.docx"', ['a.docx', 'b.docx']],
  ['inline code mid-sentence', 'the file `report final.xlsx` has totals', ['report final.xlsx']],
  ['an angle-bracketed path', 'see <docs/a.pdf>', ['docs/a.pdf']],
]
const REJECTED: [string, string][] = [
  ['an http URL', 'see https://example.com/a.pdf'],
  ['an http URL in a link', 'see [x](http://example.com/a.docx)'],
  ['an ftp URL', 'ftp://host/a.docx'],
  ['a fenced code block', 'look:\n```\ncat spec.docx\n```\n'],
  ['a tilde fence', '~~~\nreport.pdf\n~~~'],
  ['a mention', 'read @spec.docx'],
  ['a text file', 'read notes.md and data.csv'],
  ['an image', 'see shot.png'],
  ['a bare extension', 'the .docx format'],
  ['a word with docx inside', 'docx files are zips'],
  ['a legacy .doc', 'old.doc'],
]

describe('findPaths', () => {
  for (const [what, text, want] of FOUND) test(`finds ${what}`, () => expect(findPaths(text)).toEqual(want))
  for (const [what, text] of REJECTED) test(`rejects ${what}`, () => expect(findPaths(text)).toEqual([]))
  test('text after a fence still counts', () => {
    expect(findPaths('```\nold.pdf\n```\nnow read new.pdf')).toEqual(['new.pdf'])
  })
})

describe('baseName', () => {
  test('a name is drawn without control or format characters; ordinary ones stay', () => {
    const cases: [string, string][] = [
      ['/repo/docs/spec.docx', 'spec.docx'],
      ['C:\\Users\\me\\Отчёт 2026.docx', 'Отчёт 2026.docx'],
      ['/repo/a\u001b[31mred.docx', 'a?[31mred.docx'],
      ['/repo/a\u009bb.docx', 'a?b.docx'],
      ['/repo/a\u0085b\u0007c.docx', 'a?b?c.docx'],
      ['/repo/a\u202eb.docx', 'a?b.docx'],
      ['/repo/tab\there.docx', 'tab?here.docx'],
    ]
    for (const [path, name] of cases) expect(baseName(path)).toBe(name)
  })
})

describe('readRoute', () => {
  test('each converted format has one route: rewritten where Read refuses it, served at tool.run otherwise', () => {
    const cases: [string, unknown, string][] = [
      ['/r/a.docx', undefined, 'call'],
      ['/r/a.XLSX', undefined, 'call'],
      ['/r/a.xls', undefined, 'call'],
      ['/r/a.pptx', undefined, 'call'],
      ['/r/a.odt', undefined, 'call'],
      ['/r/a.ods', undefined, 'call'],
      ['/r/a.odp', undefined, 'call'],
      ['/r/a.epub', undefined, 'call'],
      ['/r/a.doc', undefined, 'call'],
      ['/r/a.pdf', undefined, 'run'],
      ['/r/a.pdf', '1-3', 'none'],
      ['/r/a.pdf', '', 'run'],
      ['/r/a.html', undefined, 'run'],
      ['/r/a.htm', undefined, 'run'],
      ['/r/a.rtf', undefined, 'run'],
      ['/r/a.eml', undefined, 'run'],
      ['/r/a.msg', undefined, 'run'],
      ['/r/a.md', undefined, 'none'],
      ['/r/a.png', undefined, 'none'],
    ]
    for (const [path, pages, route] of cases) expect(readRoute(path, pages), path).toBe(route)
  })
  test('every converted format Read refuses is in READ_REFUSED, and nothing else is', () => {
    for (const ext of CONVERTED) expect(readRoute(`/r/a${ext}`)).toBe((READ_REFUSED as readonly string[]).includes(ext) ? 'call' : 'run')
  })
})

describe('hasReadHook', () => {
  const entry = (matcher?: unknown) => ({ ...(matcher !== undefined ? { matcher } : {}), hooks: [{ type: 'command', command: 'x' }] })
  test('a PreToolUse entry that may run for Read counts; a doubt counts too', () => {
    const cases: [unknown, boolean][] = [
      [undefined, false],
      [{}, false],
      [{ PostToolUse: [entry('Read')] }, false],
      [{ PreToolUse: [] }, false],
      [{ PreToolUse: [entry('Bash')] }, false],
      [{ PreToolUse: [entry('Edit|Write')] }, false],
      [{ PreToolUse: [entry('Read')] }, true],
      [{ PreToolUse: [entry('Edit|Read')] }, true],
      [{ PreToolUse: [entry('read')] }, true],
      [{ PreToolUse: [entry()] }, true],
      [{ PreToolUse: [entry('')] }, true],
      [{ PreToolUse: [entry('*')] }, true],
      [{ PreToolUse: [entry('.*')] }, true],
      [{ PreToolUse: [entry('Re.*')] }, true],
      [{ PreToolUse: [entry('mcp__.*')] }, false],
      [{ PreToolUse: [entry('(')] }, true],
      [{ PreToolUse: [entry(42)] }, true],
      [{ PreToolUse: 'odd' }, true],
      [{ PreToolUse: ['odd'] }, true],
      [{ PreToolUse: [{ matcher: 'Read', hooks: [] }] }, false],
    ]
    for (const [hooks, expected] of cases) expect(hasReadHook(hooks), JSON.stringify(hooks)).toBe(expected)
  })

  test("a matcher is read as the engine reads it: letters, digits, _ | , space and - make a list of names; anything else a pattern", () => {
    const cases: [unknown, boolean][] = [
      ['Read', true],
      ['read', true],
      ['*', true],
      ['', true],
      [undefined, true],
      ['Edit, Read', true],
      ['Read | Write', true],
      ['Write,Read', true],
      [' Read ', true],
      ['Edit,Write', false],
      ['Read Write', false],
      ['Write', false],
      ['mcp__x__y', false],
      ['mcp__read-x', false],
      ['Re.*', true],
      ['^(Edit|Write)$', false],
      ['^(Edit|Read)$', true],
      ['[', true],
      [['Read'], true],
    ]
    for (const [matcher, expected] of cases) expect(hasReadHook({ PreToolUse: [entry(matcher)] }), JSON.stringify(matcher)).toBe(expected)
  })
})

describe('decideHanded', () => {
  // Every combination of what a Read of a handed-over path is decided from.
  const rows: HandedInput[] = []
  for (const caller of ['rewritten', 'handover', 'own', 'other'] as const)
    for (const kind of ['doc', 'picture', 'copy', 'unknown'] as const)
      for (const isServed of [false, true])
        for (const isRefused of [false, true])
          for (const original of ['allow', 'ask', 'deny', 'unknown'] as const)
            for (const hookAsk of [false, true])
              for (const engine of ['allow', 'ask', 'deny'] as const) rows.push({ caller, kind, isServed, isRefused, original, hookAsk, engine })
  const key = (i: HandedInput) => [i.caller, i.kind, i.isServed, i.isRefused, i.original, i.hookAsk, i.engine].join(' ')

  // The decision as a table, first matching line wins: caller kind isServed isRefused
  // original hookAsk engine, `*` for any.
  const TABLE: [string, Handed][] = [
    ['handover * * * * * deny', 'engine'],
    ['handover * * * * * *', 'allow'],
    ['own * * * * * *', 'deny-own'],
    ['rewritten * * * deny * *', 'deny-original'],
    ['rewritten * * * * * deny', 'engine'],
    ['rewritten copy * * allow false *', 'engine'],
    ['rewritten * * * allow false *', 'allow'],
    ['rewritten * * * * * *', 'ask-original'],
    ['other copy * * deny * *', 'deny-original'],
    ['other copy * * ask * deny', 'engine'],
    ['other copy * * ask * *', 'ask-original'],
    ['other copy * * * * *', 'engine'],
    ['other * * true * * *', 'deny-refused'],
    ['other * * * deny * *', 'deny-original'],
    ['other unknown * * * * deny', 'engine'],
    ['other unknown * * * * *', 'ask-unknown'],
    ['other * false * * * deny', 'engine'],
    ['other * false * * * *', 'ask-unknown'],
    ['other * * * * * deny', 'engine'],
    ['other picture * * allow * *', 'allow'],
    ['other * * * * * *', 'ask-original'],
  ]
  const expected = (i: HandedInput): Handed => {
    const fields = key(i).split(' ')
    const line = TABLE.find(([pattern]) => pattern.split(' ').every((p, n) => p === '*' || p === fields[n]))
    if (line === undefined) throw new Error(`no line for ${key(i)}`)
    return line[1]
  }
  const effective = (i: HandedInput, h: Handed) => (h === 'engine' ? i.engine : h === 'allow' ? 'allow' : h.startsWith('ask') ? 'ask' : 'deny')

  test('every combination, against the table', () => {
    expect(rows.length).toBe(4 * 4 * 2 * 2 * 4 * 2 * 3)
    for (const i of rows) expect(decideHanded(i), key(i)).toBe(expected(i))
  })

  test('how many combinations end in each answer: any change shows here', () => {
    const counts: Record<string, number> = {}
    for (const i of rows) counts[decideHanded(i)] = (counts[decideHanded(i)] ?? 0) + 1
    expect(counts).toEqual({ engine: 324, allow: 284, 'ask-original': 196, 'ask-unknown': 48, 'deny-original': 156, 'deny-refused': 144, 'deny-own': 384 })
  })

  test('VeroDotto allows outright only its own handover, the rewritten Read of an allowed original, and a picture of a delivered, allowed original', () => {
    const allowing = new Set(rows.filter(i => decideHanded(i) === 'allow').map(i => `${i.caller} ${i.kind}`))
    expect([...allowing].sort()).toEqual([
      'handover copy', 'handover doc', 'handover picture', 'handover unknown',
      'other picture',
      'rewritten doc', 'rewritten picture', 'rewritten unknown',
    ])
    for (const i of rows.filter(r => r.caller === 'other' && decideHanded(r) === 'allow')) {
      expect(i.isServed && !i.isRefused && i.original === 'allow' && i.engine !== 'deny', key(i)).toBe(true)
    }
    for (const i of rows.filter(r => r.caller === 'rewritten' && decideHanded(r) === 'allow')) {
      expect(i.original === 'allow' && !i.hookAsk && i.engine !== 'deny', key(i)).toBe(true)
    }
  })

  test('never looser than the engine deny, nor than a denied or refused original', () => {
    for (const i of rows) {
      const d = effective(i, decideHanded(i))
      if (i.engine === 'deny') expect(d, key(i)).toBe('deny')
      if (i.caller !== 'handover' && i.original === 'deny') expect(d, key(i)).toBe('deny')
      // VeroDotto's own Read is never asked: for that call the engine turns a question into a yes
      if (i.caller === 'own') expect(d, key(i)).toBe('deny')
      if (i.caller === 'other' && i.isRefused && i.kind !== 'copy') expect(d, key(i)).toBe('deny')
      if (i.caller === 'other' && !i.isServed && i.kind !== 'copy') expect(d === 'allow', key(i)).toBe(false)
      if (i.caller === 'rewritten' && i.hookAsk) expect(d === 'allow', key(i)).toBe(false)
    }
  })
})

describe('isOtherInput', () => {
  test('only a change of what the call would read counts', () => {
    const handed = { file_path: '/r/a.docx', offset: 3 }
    expect(isOtherInput({ file_path: '/r/a.docx', offset: 3 }, handed)).toBe(false)
    expect(isOtherInput({ file_path: '/r/a.docx', offset: 3, limit: undefined }, handed)).toBe(false)
    expect(isOtherInput({ file_path: '/r/b.docx', offset: 3 }, handed)).toBe(true)
    expect(isOtherInput({ file_path: '/r/a.docx' }, handed)).toBe(true)
    expect(isOtherInput({ file_path: '/r/a.docx', offset: 3, limit: 5 }, handed)).toBe(true)
    expect(isOtherInput('odd', handed)).toBe(true)
  })
})

describe('the reasons a question or a refusal gives', () => {
  test('a name is quoted, its control and format characters escaped, never raw', () => {
    const cases: [string, string][] = [
      ['/r/spec.docx', '"/r/spec.docx"'],
      ['/r/a\nb.docx', '"/r/a\\nb.docx"'],
      ['/r/a\u202eb.docx', '"/r/a\\u202eb.docx"'],
      ['/r/a\u2028b.docx', '"/r/a\\u2028b.docx"'],
      ['/r/a"b.docx', '"/r/a\\"b.docx"'],
      ['/r/Отчёт.docx', '"/r/Отчёт.docx"'],
    ]
    for (const [path, shown] of cases) expect(quoted(path)).toBe(shown)
    for (const text of [askReason('/r/a\nb\u202e.docx'), unknownReason('/r/a\nb.md'), deniedText('/r/a\nb\u202e.docx'), asksText('/r/a\nb.docx'), refusedReason('/r/a\nb\u202e.docx')]) {
      expect(/[\n\r\u202e\u2028]/.test(text), text).toBe(false)
    }
    expect(askReason('/r/spec.docx')).toBe('Read "/r/spec.docx" (as markdown, converted by VeroDotto)')
    expect(deniedText('/r/spec.docx')).toBe('Your permission rules deny reading "spec.docx"; VeroDotto leaves it alone.')
    expect(refusedReason('/r/spec.docx')).toBe('Reading "/r/spec.docx" was refused; VeroDotto does not hand over its converted text.')
    expect(untrackedReason()).toBe('VeroDotto lost track of the document this Read was for, so it is not read; read the document again.')
  })
})

describe('paths in the cache', () => {
  test('isWithin ignores case and slashes, and holds the folder itself', () => {
    const cases: [string, string, boolean][] = [
      ['/h/.cache/verodotto/docs/a/doc.md', '/h/.cache/verodotto/docs', true],
      ['/H/.Cache/VeroDotto/DOCS/a/doc.md', '/h/.cache/verodotto/docs', true],
      ['C:\\Users\\me\\verodotto\\docs\\a', 'c:/Users/me/verodotto/docs', true],
      ['/h/.cache/verodotto/docs', '/h/.cache/verodotto/docs/', true],
      ['/h/.cache/verodotto/docsx/a', '/h/.cache/verodotto/docs', false],
      ['/h/.cache/verodotto', '/h/.cache/verodotto/docs', false],
    ]
    for (const [path, dir, expected] of cases) expect(isWithin(path, dir), `${path} in ${dir}`).toBe(expected)
  })
  test('the default location pattern', () => {
    expect(isDefaultDocs('/home/me/.cache/verodotto/docs/a/doc.md')).toBe(true)
    expect(isDefaultDocs('/home/me/.cache/VeroDotto/Docs')).toBe(true)
    expect(isDefaultDocs('C:\\Users\\me\\.cache\\verodotto\\docs\\x')).toBe(true)
    expect(isDefaultDocs('/home/me/verodotto-docs/a')).toBe(false)
    expect(isDefaultDocs('/home/me/project/docs/a.md')).toBe(false)
  })
  test('globRoot: the folder a pattern starts in', () => {
    const cases: [string, string][] = [
      ['/h/c/docs/**/*.md', '/h/c/docs'],
      ['/h/c/docs/a/doc.md', '/h/c/docs/a/doc.md'],
      ['/h/c/do*', '/h/c'],
      ['**/*.md', ''],
    ]
    for (const [pattern, root] of cases) expect(globRoot(pattern), pattern).toBe(root)
  })
})

describe('remember', () => {
  test('a key set again moves to the end; past the cap the oldest go', () => {
    const map = new Map<string, number>()
    for (const [k, v] of [['a', 1], ['b', 2], ['c', 3]] as const) remember(map, k, v, 3)
    remember(map, 'a', 4, 3)
    remember(map, 'd', 5, 3)
    expect([...map.entries()]).toEqual([['c', 3], ['a', 4], ['d', 5]])
  })
})

describe('the row for a document the organization hooks', () => {
  test('says why it was not converted', () => {
    expect(bandLine([{ name: 'spec.docx', path: '/r/spec.docx', state: 'kept', reason: 'org-hooks' }])).toBe(
      'spec.docx not converted: your organization checks every Read with its own hooks',
    )
  })
})
