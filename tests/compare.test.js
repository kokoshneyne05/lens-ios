import test from 'node:test'
import assert from 'node:assert/strict'
import { compare, searchFiles } from '../src/compare.js'

test('literal cross-file search counts UTF16 columns and limits output', () => {
  const rows = searchFiles(['a\n♥️[abc]\n', 'b[abc] [abc]'], '[abc]')
  assert.deepEqual(
    rows.map(({ file, line, column }) => [file, line, column]),
    [
      [0, 2, 3],
      [1, 1, 2],
      [1, 1, 8],
    ],
  )
  assert.equal(searchFiles(['aa'.repeat(500)], 'a').length, 100)
  assert.deepEqual(searchFiles(['a'], 'x'), [])
})
test('line comparison, minified input, and limits', () => {
  assert.deepEqual(compare('a', 'a'), { added: 0, removed: 0, rows: [] })
  const prefix = 'first\n' + 'X'.repeat(2600)
  const r = compare(prefix + 'old\nend', prefix + 'new\nend')
  assert.equal(r.added, 1)
  assert.equal(r.removed, 1)
  assert.deepEqual(
    r.rows.map((x) => [x.side, x.line, x.column]),
    [
      [0, 2, 2601],
      [1, 2, 2601],
    ],
  )
  assert.match(r.rows[1].sample, /new/)
  assert.ok(r.rows[1].sample.length < 200)
  assert.equal(compare('', 'x\n'.repeat(261)).rows.length, 160)
  assert.throws(() => compare('', 'x'.repeat(2500001)))
})
