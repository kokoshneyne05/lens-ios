import test from 'node:test'
import assert from 'node:assert/strict'
import { zipSync, strToU8 } from 'fflate'
import { readSnapshot } from '../src/snapshots.js'
import { analyze, summary } from '../src/analysis.js'

const host = 'https://example.test/'
const snapshot = {
  kind: 'snapshot',
  url: host,
  html: '<script src="/one.js"></script><iframe src="/app"></iframe>',
  resources: [{ url: host + 'one.js', source: 'script', start: 22, duration: 9, bytes: 127 }],
  journal: { events: [{ kind: 'policy', tag: 'style-src-attr', disposition: 'report' }] },
}
function pack(report, version = 3, patch = {}) {
  const members = { 'report.json': strToU8(JSON.stringify({ ...summary(report), version })) }
  report.files.forEach((f, i) => (members['sources/' + (i + 1) + '-test.txt'] = strToU8(f.text)))
  return {
    role: 'lenszip',
    name: 'lens.zip',
    text: Buffer.from(zipSync({ ...members, ...patch })).toString('base64'),
  }
}
test('legacy Lens archive plus extended timing JSON and a duplicate text fragment', () => {
  const report = analyze(snapshot)
  const more = {
    name: 'extra.json',
    text: JSON.stringify({ entries: [...report.entries, { url: host + 'later', start: 99 }] }),
  }
  const combined = readSnapshot([pack(report, 2), more, { name: 'part.txt', text: 'src="/one.js"' }])
  const result = analyze(combined)
  assert.equal(result.entries.length, 2)
  assert.equal(result.files.length, 1)
  assert.equal(result.coverage.stylesheetViolations, 1)
  assert.equal(result.coverage.unknownStatus, 2)
  assert.equal(result.coverage.frameDocuments, 0)
  assert.equal(result.coverage.frameTags, 1)
  assert.deepEqual(result.coverage.missing, [host + 'one.js'])
  assert.equal(result.journal[0].disposition, 'report')
  assert.equal(
    readSnapshot([pack(report), { ...more, text: more.text.replace('one.js', 'two.js') }]).resources.length,
    1,
  )
})
test('archive import rejects altered text, unexpected paths, and unsupported versions', () => {
  const report = analyze(snapshot)
  assert.throws(
    () =>
      readSnapshot([pack(report, 3, { 'sources/1-test.txt': strToU8(snapshot.html.replace('one', 'two')) })]),
    /SHA-256/,
  )
  assert.throws(() => readSnapshot([pack(report, 3, { '../unsafe': strToU8('bad') })]), /ZIP/)
  assert.throws(() => readSnapshot([pack(report, 99)]), /снимок/)
})
test('HAR sidecar only contributes matching JS text with provenance and no metadata', () => {
  const row = (url, status = 200) => ({
    request: { url, method: 'GET', headers: [{ name: 'private', value: 'HIDDEN' }] },
    response: {
      status,
      content: {
        mimeType: 'application/javascript; charset=utf-8',
        encoding: 'base64',
        text: btoa('const ready = 1'),
      },
    },
  })
  const side = {
    name: 'local.har',
    text: JSON.stringify({
      log: {
        entries: [
          row(host + 'one.js', 403),
          row('https://outside.test/one.js'),
          row(host + 'one.js?key=HIDDEN'),
          row(host + 'one.js'),
        ],
      },
    }),
  }
  const report = analyze(readSnapshot([pack(analyze(snapshot)), side]))
  assert.equal(report.files.length, 2)
  assert.equal(report.files[1].role, 'har')
  assert.equal(report.files[1].text, 'const ready = 1')
  assert.equal(report.coverage.withText, 1)
  assert.equal(report.entries.length, 1)
  assert.ok(!JSON.stringify(report).includes('HIDDEN'))
  assert.equal(analyze(readSnapshot([pack(report)])).files[1].role, 'har')
})
test('MP4 marker requires a matching header, arbitrary base64 remains flagged', () => {
  const example = (value) =>
    analyze({
      ...snapshot,
      html: '<video src="data:video/mp4;base64,' + btoa(value + 'z'.repeat(1600)) + '"></video>',
    })
  assert.ok(example('0000ftyp').findings.some((x) => x.title.endsWith('MP4')))
  assert.ok(example('0000nope').findings.some((x) => x.title === 'Длинная кодированная строка'))
})
