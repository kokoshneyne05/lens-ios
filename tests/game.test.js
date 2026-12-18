import test from 'node:test'
import assert from 'node:assert/strict'
import { analyze, summary } from '../src/analysis.js'
import { gameAsset, gameActivity, groupsByHost } from '../src/game.js'
import { readAssets } from '../src/assets.js'
import { readSnapshot } from '../src/snapshots.js'
import { strToU8, zipSync } from 'fflate'
const zip = (data) => Buffer.from(zipSync(data)).toString('base64')
const game = 'https://site.test/games/demo/'

test('game activity covers the entry, child frame and its CDN resources without guessing unrelated paths', () => {
  const report = analyze({
    kind: 'snapshot',
    html: '<html></html>',
    url: 'https://site.test/',
    frames: [
      { id: 1, url: game },
      { id: 2, parent: 1, url: 'https://site.test/player/' },
    ],
    resources: [
      { source: 'iframe', url: game },
      { frame: 1, url: 'https://assets.test/main.js?private=1', status: 200, transfer: 123 },
      { frame: 2, url: 'https://assets.test/build.wasm.br', status: 404, transfer: 22 },
      { url: 'https://assets.test/catalog.css', status: 200 },
    ],
  })
  const active = gameActivity(report)
  assert.equal(active.rows.size, 3)
  assert.equal(active.child, 2)
  assert.equal(active.scripts, 1)
  assert.equal(active.assets, 1)
  assert.equal(active.errors, 1)
  assert.equal(active.transferred, 145)
  const hosts = groupsByHost([...active.rows].map((r, i) => ({ r, i })))
  assert.deepEqual(hosts[0], { host: 'assets.test', first: 1, count: 2, bytes: 145, errors: 1 })
  assert.equal(gameAsset({ url: game + 'bundle.data.gz' }), 'Данные игры')
  assert.equal(gameAsset({ url: game + 'game.wasm.br' }), 'WASM')
})
test('24,000 network rows survive snapshot normalization and compressed ZIP reopen', () => {
  const resources = Array.from({ length: 24001 }, (_, i) => ({
    url: game + i + '.js',
    source: 'script',
    start: i,
    frame: i >= 12000 ? 1 : null,
  }))
  const result = analyze({
    kind: 'snapshot',
    html: '<html></html>',
    url: game,
    resources,
    traffic: resources.slice(0, 3200),
    frames: [{ id: 1, url: game }],
    journal: { events: Array.from({ length: 4002 }, () => ({ kind: 'load' })) },
  })
  assert.equal(result.entries.length, 24000)
  assert.equal(result.calls.length, 3000)
  assert.equal(result.journal.length, 4000)
  const text = zip({
    'report.json': strToU8(JSON.stringify(summary(result))),
    'sources/1-DOM.html.txt': strToU8(result.files[0].text),
  })
  const copy = readSnapshot([{ role: 'lenszip', text }])
  assert.equal(copy.resources.length, 24000)
  assert.equal(copy.resources[23999].frame, 1)
  assert.ok(result.notes.some((x) => x.includes('24 000')))
})
test('HAR rows past legacy 1500 and code in offline ZIPs are evaluated as text only', () => {
  const entries = Array.from({ length: 1620 }, (_, i) => ({ request: { url: game + i, method: 'GET' } }))
  const r = analyze({
    kind: 'files',
    files: [{ name: 'large.har', text: JSON.stringify({ log: { entries } }) }],
  })
  assert.equal(r.entries.length, 1620)
  const content = readAssets(
    zip({
      'game/boot.js': strToU8('eval("globalThis.WRONG=true")'),
      'game/sample.wasm': new Uint8Array([0, 97, 115, 109]),
    }),
  )
  const scan = analyze(content)
  assert.equal(scan.files.length, 1)
  assert.equal(scan.files[0].type, 'JS')
  assert.equal(scan.findings[0].level, 0)
  assert.ok(scan.notes.some((n) => n.includes('пропущено файлов 1')))
  assert.equal(globalThis.WRONG, undefined)
  assert.throws(() => readAssets(zip({ '../../test.js': strToU8('bad') })))
})

test('shared catalogue files under games are not attributed to the actual game frame', () => {
  const report = analyze({
    kind: 'snapshot',
    url: 'https://site.test/',
    html: '<iframe src="/games/demo/"></iframe>',
    resources: [
      { url: 'https://site.test/games/art/thumb.png', source: 'img' },
      { url: 'https://site.test/games/catalog.js', source: 'script' },
      { url: 'https://site.test/games/demo-next/start.js', source: 'script' },
      { url: 'https://outside.test/games/demo/main.js', source: 'script' },
      { url: game, source: 'iframe' },
    ],
  })
  const selected = gameActivity(report)
  assert.equal(selected.rows.size, 1)
  assert.equal([...selected.rows][0].source, 'iframe')
  assert.equal(selected.scripts, 0)
})
