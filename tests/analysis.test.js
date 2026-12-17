import test from 'node:test'
import assert from 'node:assert/strict'
import { gzipSync, deflateSync } from 'node:zlib'
import { analyze, cleanURL, decode, summary } from '../src/analysis.js'
import { defaults, simulate } from '../src/environment.js'
import { demo } from '../src/demo.js'

test('report keeps request observations separate from discovered links', () => {
  const r = analyze(demo)
  assert.equal(r.entries.length, 6)
  assert.equal(r.references.length, 4)
  assert.equal(r.findings[0].line, 3)
  assert.equal(r.findings[0].column, 18)
  assert.equal(r.storage.databases[0].stores[1], 'images')
  assert.equal(r.files[1].role, 'cache')
  assert.equal(r.dom.filter((n) => n.tag === 'main').length, 1)
  assert.equal(r.findings.filter((s) => s.level === 0).length, 1)
})
test('untrusted markup remains text, query strings and credentials are omitted from paths', () => {
  const sample =
    '<base href="https://test.test/sub/"><script src="a.js?token=s"></script><img src="data:image/png;base64,QQ=="><script>globalThis.leaked=1</script>'
  const r = analyze({ kind: 'files', files: [{ name: 'a.html', text: sample }] })
  assert.equal(globalThis.leaked, undefined)
  assert.equal(r.references[0].url, 'https://test.test/sub/a.js')
  assert.equal(r.references[1].url, 'data:')
  assert.equal(cleanURL('https://user:pass@t.test/p?k=secret#frag'), 'https://t.test/p')
  assert.equal(cleanURL('blob:https://site.test/t'), 'blob:')
  assert.equal(r.entries.length, 0)
  assert.doesNotMatch(JSON.stringify(summary(r)), /token=s|base64|leaked/)
})
test('HAR decodes text bodies without replaying or exporting private fields', () => {
  const entry = {
    request: { url: 'https://lab.test/f.js?priv=secret', method: 'GET', headers: [{ value: 'private' }] },
    response: {
      status: 201,
      content: {
        mimeType: 'application/javascript',
        encoding: 'base64',
        text: Buffer.from('eval("untrusted")').toString('base64'),
      },
    },
  }
  const text = JSON.stringify({ log: { entries: [entry] } })
  const r = analyze({ kind: 'files', files: [{ name: 'page.har', text }] })
  assert.equal(r.entries[0].status, 201)
  assert.equal(r.files[0].type, 'JS')
  assert.equal(r.findings[0].level, 0)
  assert.doesNotMatch(JSON.stringify(summary(r)), /untrusted|private|secret/)
  assert.throws(() => analyze({ kind: 'files', files: [{ name: 'error.har', text: 'not JSON' }] }), /HAR/)
})
test('UTF-8 text digest, exact markers, number of matches', () => {
  const r = analyze(
    {
      kind: 'files',
      files: [
        { name: 'test.txt', text: 'abc' },
        { name: 'two.js', text: 'eval("x"); eval("y")' },
      ],
    },
    ['abc', '[.*]'],
  )
  assert.equal(r.files[0].hash, 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
  assert.equal(r.findings.length, 2)
  assert.equal(r.findings[0].count, 2)
})
test('decoder round-trips UTF-8 and limits expansion', async () => {
  const plain = 'Код 🧭'
  assert.equal(await decode('base64', Buffer.from(plain).toString('base64url')), plain)
  assert.equal(await decode('url', encodeURIComponent(plain)), plain)
  assert.equal(await decode('hex', Buffer.from(plain).toString('hex')), plain)
  assert.equal(await decode('unicode', '\\u041A\\u043E\\u0434\\x21'), 'Код!')
  assert.equal(await decode('gzip', gzipSync(plain).toString('base64')), plain)
  assert.equal(await decode('deflate', deflateSync(plain).toString('base64')), plain)
  await assert.rejects(decode('gzip', gzipSync('x'.repeat(4100000)).toString('base64')), /4 МБ/)
  await assert.rejects(decode('hex', 'FF0'))
  await assert.rejects(decode('base64', '???'))
})
test('local environment settings only affect supported expressions', () => {
  const files = [
    {
      text: 'navigator.standalone; display-mode: browser; innerWidth < 430; navigator.maxTouchPoints === 0; navigator.language === "ru-RU"; DeviceMotionEvent',
    },
  ]
  assert.deepEqual(
    simulate(files, defaults).map((x) => x.value),
    [false, true, false, true, false, true],
  )
  assert.deepEqual(
    simulate(files, { ...defaults, standalone: true, width: 800, motion: true }).map((x) => x.value),
    [true, false, true, false, false, true],
  )
})
test('model profiles yield expected results for simple comparisons', () => {
  const text = 'navigator.platform === "MacIntel"; navigator.userAgent.includes("iPhone")'
  assert.deepEqual(
    simulate([{ text }], defaults).map((x) => x.value),
    [false, true],
  )
  assert.deepEqual(
    simulate([{ text }], { ...defaults, device: 'iPad' }).map((x) => x.value),
    [true, false],
  )
})
test('userscript review labels requested privileges and dependencies without including their URLs in the summary', () => {
  const text =
    '// ==UserScript==\n// @name Note\n// @match https://*/*\n// @grant GM_getValue\n// @require https://demo.test/a?private=123\n// ==/UserScript==\nglobalThis.testExecuted=true'
  const r = analyze({ kind: 'files', files: [{ name: 'sample.user.js', text }] })
  assert.equal(r.userscripts[0].rows.filter((x) => x.flag).length, 3)
  assert.equal(globalThis.testExecuted, undefined)
  assert.doesNotMatch(JSON.stringify(summary(r)), /private=123|testExecuted/)
})
test('only decode static literals and never execute input', () => {
  const text =
    '// atob("U0VDUkVU")\nconst a=atob("SGVsbG8="); const b=decodeURIComponent("x%20y"); String.fromCharCode(65,66); atob(globalThis.testExecuted=true);'
  const r = analyze({ kind: 'files', files: [{ name: 'sample.js', text }] })
  assert.deepEqual(
    r.fragments.map((f) => f.text),
    ['Hello', 'x y', 'AB'],
  )
  assert.equal(globalThis.testExecuted, undefined)
  assert.doesNotMatch(JSON.stringify(summary(r)), /Hello|SGVsbG8/)
})
test('compare supported conditions without evaluating arbitrary branches', async () => {
  const { compareModes } = await import('../src/environment.js')
  const text =
    '<script>if(matchMedia("(display-mode: standalone)").matches && innerWidth < 430) console.log(0); if(window.unknown() || navigator.standalone) console.log(1);</script>'
  const report = analyze({ kind: 'files', files: [{ name: 'index.html', text }] })
  assert.equal(report.conditions.length, 1)
  assert.deepEqual(compareModes(report.conditions[0].tree, defaults), [false, true])
  assert.deepEqual(compareModes(report.conditions[0].tree, { ...defaults, width: 1000 }), [false, false])
})
test('schema and events are minimized and normalized', () => {
  const r = analyze({
    ...demo,
    journal: {
      events: [
        {
          kind: 'add',
          tag: 'script',
          url: 'https://demo.test/a.js?private=123',
          ms: 3,
          body: 'private-value',
        },
      ],
    },
  })
  assert.equal(r.storage.databases[0].schema[0].count, 42)
  assert.equal(r.journal[0].url, 'https://demo.test/a.js')
  assert.doesNotMatch(JSON.stringify(summary(r)), /private=123|private-value/)
})

test('local source map imports only embedded files, without lookups or paths', () => {
  const map = {
    version: 3,
    sources: ['https://lab.test/src/a.js?q=s', '../../empty.js', 'b.css'],
    sourcesContent: ['const yo=42', null, 'p{color:red}'],
  }
  const f = { name: 'index.js.map', text: JSON.stringify(map) }
  const r = analyze({ kind: 'files', files: [f] })
  assert.deepEqual(
    r.files.map((x) => x.name),
    ['index.js.map', 'a.js', 'b.css'],
  )
  assert.equal(r.files[1].role, 'map')
  assert.equal(r.entries.length, 0)
  const index = JSON.stringify({ version: 3, sections: [{ map }, { url: 'https://lab.test/foo.map' }] })
  assert.equal(analyze({ kind: 'files', files: [{ ...f, text: index }] }).files.length, 3)
  assert.equal(analyze({ kind: 'files', files: [{ ...f, role: 'source' }] }).files.length, 1)
})
test('a DOM comparison does not imply network requests', () => {
  const f = { role: 'dom', name: 'test.html', text: '<h1>demo</h1>', url: 'https://lab.test/' }
  const r = analyze({ kind: 'files', files: [f, f] })
  assert.equal(r.entries.length, 0)
  assert.equal(r.files.length, 2)
})
