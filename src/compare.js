import { diffLines } from 'diff'

function excerpt(text, offset) {
  const start = Math.max(0, offset - 54)
  return (start ? '…' : '') + text.slice(start, offset + 120) + (text.length > offset + 120 ? '…' : '')
}

// Bounded, literal, case-sensitive search. Line and column use the same UTF-16 offsets as the viewer.
export function searchFiles(files, query) {
  if (!query || query.length > 160 || query.includes('\n')) return []
  const rows = []
  for (const [file, text] of files.entries()) {
    let line = 1,
      start = 0,
      pos = 0
    while ((pos = text.indexOf(query, pos)) !== -1) {
      let end
      while ((end = text.indexOf('\n', start)) !== -1 && end < pos) {
        start = end + 1
        line++
      }
      const sample = text.slice(Math.max(start, pos - 54), Math.min(end < 0 ? text.length : end, pos + 120))
      rows.push({ file, line, column: pos - start + 1, sample })
      if (rows.length >= 100) return rows
      pos += query.length
    }
  }
  return rows
}

export function compare(before, after) {
  if (Math.max(before.length, after.length) > 2500000)
    throw Error('Лимит сравнения — 2,5 млн символов на файл.')
  const changes = diffLines(before, after, { maxEditLength: 2000, timeout: 1400 })
  if (!changes) throw Error('Слишком много различий. Выберите меньшие фрагменты.')
  let added = 0,
    removed = 0
  const lines = [1, 1],
    rows = []
  for (const [index, chunk] of changes.entries()) {
    if (!chunk.added && !chunk.removed) {
      lines[0] += chunk.count
      lines[1] += chunk.count
      continue
    }
    const side = chunk.added ? 1 : 0
    if (side) added += chunk.count
    else removed += chunk.count
    const adjacent = changes[index + (side ? -1 : 1)]
    const peer = adjacent && (side ? adjacent.removed : adjacent.added) ? adjacent.value.split('\n', 160) : []
    const values = chunk.value.split('\n', 160)
    for (let i = 0; i < Math.min(chunk.count, 160) && rows.length < 160; i++) {
      const s = values[i],
        other = peer[i] || ''
      let offset = 0
      while (offset < s.length && s[offset] === other[offset]) offset++
      rows.push({ side, line: lines[side] + i, column: offset + 1, sample: excerpt(s, offset) })
    }
    lines[side] += chunk.count
  }
  return { added, removed, rows }
}
