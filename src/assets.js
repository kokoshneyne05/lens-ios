import { unzipSync } from 'fflate'

// Inspect a user-selected download offline. Do not mount, run, or recursively expand an archive.
export function readAssets(encoded) {
  if (!encoded || encoded.length > 32000000) throw Error('Размер ZIP для просмотра ограничен 24 МБ.')
  const names = new Set()
  let budget = 10000000,
    selected = 0,
    skipped = 0
  let members
  try {
    members = unzipSync(
      Uint8Array.from(atob(encoded), (c) => c.charCodeAt(0)),
      {
        filter: (f) => {
          if (
            names.size >= 10000 ||
            f.name.length > 1024 ||
            names.has(f.name) ||
            /^([\\/]|[a-z]:)/i.test(f.name) ||
            f.name.includes('\\') ||
            /[\0-\x1f\u202a-\u202e\u2066-\u2069]/.test(f.name) ||
            f.name.split('/').some((k) => ['..', '.', '__proto__', 'constructor', 'prototype'].includes(k))
          )
            throw Error()
          names.add(f.name)
          if (f.name.endsWith('/')) return false
          if (
            selected >= 75 ||
            f.originalSize > Math.min(budget, 2500000) ||
            !/\.(?:m?js|cjs|html?|css|json|txt|webmanifest)(?:\.txt)?$/i.test(f.name) ||
            ![0, 8].includes(f.compression)
          ) {
            skipped++
            return false
          }
          budget -= f.originalSize
          selected++
          return true
        },
      },
    )
  } catch {
    throw Error('ZIP повреждён, зашифрован или содержит неподдерживаемые пути или формат.')
  }
  const decoder = new TextDecoder('utf-8', { fatal: true })
  const files = []
  for (const [path, bytes] of Object.entries(members)) {
    try {
      const text = decoder.decode(bytes)
      if (!text || text.includes('\0')) throw Error()
      const name = path.replace(/(\.(?:m?js|cjs|html?|css|json))\.txt$/i, '$1').slice(-220)
      files.push({ name, text, role: 'asset' })
    } catch {
      skipped++
    }
  }
  return {
    kind: 'files',
    files,
    archived: true,
    assetNote:
      'Локальный ZIP · открыто текстов ' +
      files.length +
      ' · пропущено файлов ' +
      skipped +
      '. Проанализированы только открытые тексты. Вложенные архивы не раскрываются.',
  }
}
