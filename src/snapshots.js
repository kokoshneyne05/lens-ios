import { unzipSync } from 'fflate'
import { sha256 } from '@noble/hashes/sha2.js'
import { bytesToHex } from '@noble/hashes/utils.js'

// Parse only plain, bounded Lens snapshots, in the local worker. Never extract paths to disk.
export function readSnapshot(files) {
  const zip = files.filter((f) => f.role === 'lenszip')
  if (zip.length !== 1) throw Error('Выберите один ZIP снимка Lens.')
  if (zip[0].text.length > 32000000) throw Error('ZIP больше 24 МБ.')
  const names = new Set()
  let budget = 48000000
  let parts
  try {
    parts = unzipSync(
      Uint8Array.from(atob(zip[0].text), (c) => c.charCodeAt(0)),
      {
        filter: (f) => {
          if (
            names.size >= 81 ||
            names.has(f.name) ||
            f.originalSize > (f.name === 'report.json' ? 36000000 : 12000000) ||
            !/^(?:report\.json|sources\/\d{1,2}-[A-Za-z0-9._-]{0,90}\.txt)$/.test(f.name) ||
            (budget -= f.originalSize) < 0
          )
            throw Error()
          names.add(f.name)
          return true
        },
      },
    )
  } catch {
    throw Error('Нужен корректный ZIP снимка Lens с report.json и папкой sources.')
  }
  const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true })
  const meta = JSON.parse(utf8.decode(parts['report.json']))
  if (
    meta?.kind !== 'snapshot' ||
    ![2, 3].includes(meta.version) ||
    !Array.isArray(meta.files) ||
    meta.files[0]?.role !== 'dom' ||
    !Array.isArray(meta.entries) ||
    meta.files.length + 1 !== names.size
  )
    throw Error('Этот архив не содержит снимок вкладки Lens.')
  let total = 0
  const sources = meta.files.map((file, i) => {
    const prefix = 'sources/' + (i + 1) + '-'
    const bytes = parts[[...names].find((n) => n.startsWith(prefix))]
    if (!bytes || bytes.length !== file.size || bytesToHex(sha256(bytes)) !== file.hash)
      throw Error('Размер или SHA-256 исходника не совпадает с отчётом.')
    const text = utf8.decode(bytes)
    if ((total += text.length) > 12000000) throw Error('Снимок слишком большой.')
    return {
      text,
      name: typeof file.name === 'string' ? file.name.slice(0, 200) : 'Source.txt',
      cacheSlot: Number.isInteger(file.cacheSlot) ? file.cacheSlot : undefined,
      url: typeof file.url === 'string' ? file.url : '',
      role: ['frame', 'dom', 'cache', 'source', 'decoded', 'har'].includes(file.role) ? file.role : 'file',
    }
  })
  const notes = [
    'ZIP Lens · размеры и SHA-256 совпадают с внутренним отчётом. Происхождение архива этим не подтверждается.',
  ]
  const sidecars = []
  let resources = meta.entries
  for (const file of files) {
    if (file.role === 'lenszip') continue
    if (/\.har$/i.test(file.name)) {
      sidecars.push(file)
      continue
    }
    if (/\.json$/i.test(file.name)) {
      let side
      try {
        side = JSON.parse(file.text)
      } catch {}
      if (
        Array.isArray(side?.entries) &&
        resources.length &&
        side.entries.length >= resources.length &&
        side.entries.length <= 24000 &&
        resources.every((entry, index) =>
          ['url', 'from', 'frame', 'start', 'duration', 'source', 'bytes'].every(
            (key) => entry?.[key] === side.entries[index]?.[key],
          ),
        )
      ) {
        const more = side.entries.length - resources.length
        notes.push(
          'Совпало записей сети · ' + resources.length + '. Добавлено из отдельного журнала · ' + more + '.',
        )
        resources = side.entries
        continue
      }
    }
    if (file.text && sources[0].text.includes(file.text))
      notes.push('Выбранный текст уже содержится в главном DOM.')
    else notes.push('Не связанный со снимком файл пропущен. Для изучения откройте его отдельно.')
  }
  const frames = Array.isArray(meta.frames)
    ? meta.frames.slice(0, 16).map((frame) => {
        const ref = sources[frame?.file]
        return { ...frame, html: ref?.role === 'frame' ? ref.text : undefined }
      })
    : []
  const cached = sources.slice(1).filter((f) => f.role !== 'frame')
  if (
    cached.length > 60 ||
    frames.filter((f) => f.html).length !== sources.filter((f) => f.role === 'frame').length
  )
    throw Error('Некорректный состав снимка.')
  // Accept only matching JavaScript texts from explicitly selected local HARs.
  // Never import HTTP headers, request bodies, or replay a request.
  const key = (url) => {
    try {
      const u = new URL(url)
      if (/^https?:$/.test(u.protocol) && !u.username && !u.password) return u.origin + u.pathname
    } catch {}
    return ''
  }
  const paths = new Set(
    resources
      .slice(0, 24000)
      .filter((r) => r?.source === 'script' || /\.m?js$/i.test(r?.url))
      .map((r) => key(r.url))
      .filter(Boolean),
  )
  for (const file of cached) if (file.text) paths.delete(key(file.url))
  for (const side of sidecars) {
    let count = 0
    let entries
    try {
      entries = JSON.parse(side.text)?.log?.entries
    } catch {}
    if (!Array.isArray(entries)) throw Error('Не удалось прочитать сопутствующий HAR.')
    for (const row of entries.slice(0, 24000)) {
      if (cached.length >= 60) break
      const url = key(row?.request?.url)
      const content = row?.response?.content
      if (
        !paths.has(url) ||
        row.request.method !== 'GET' ||
        row.response?.status !== 200 ||
        !/^(application|text)\/(?:x-)?(?:java|ecma)script(?:;|$)/i.test(content?.mimeType) ||
        typeof content?.text !== 'string' ||
        !content.text ||
        content.text.length > 2000000
      )
        continue
      try {
        const text =
          content.encoding === 'base64'
            ? utf8.decode(Uint8Array.from(atob(content.text), (c) => c.charCodeAt(0)))
            : content.encoding
              ? ''
              : content.text
        if (!text || total + text.length > 12000000 || text.includes('\0')) continue
        total += text.length
        cached.push({
          url,
          role: 'har',
          name: url.split('/').pop()?.endsWith('.js') ? url.split('/').pop() : 'HAR-' + (count + 1) + '.js',
          text,
        })
        paths.delete(url)
        count++
      } catch {}
    }
    notes.push('Добавлено текстов JS из HAR по совпадению пути · ' + count + '. Версия может отличаться.')
  }
  return {
    kind: 'snapshot',
    archived: true,
    html: sources[0].text,
    url: sources[0].url,
    resources,
    cached,
    frames,
    extended: meta.extended === true,
    traffic: meta.calls,
    storage: meta.storage,
    journal: { events: meta.journal },
    notes: notes.concat(Array.isArray(meta.notes) ? meta.notes.slice(0, 6) : []),
  }
}

export function coverage(r) {
  const linked = new Set(),
    bodies = new Set()
  for (const row of r.references) if (row.source === 'script' && row.url) linked.add(row.url)
  for (const row of r.entries) if (row.type === 'JS' && row.url) linked.add(row.url)
  for (const file of r.files) if (file.type === 'JS' && file.url && file.text.length) bodies.add(file.url)
  const missing = [...linked].filter((u) => !bodies.has(u))
  return {
    scriptPaths: linked.size,
    withText: linked.size - missing.length,
    unknownStatus: r.entries.filter((e) => !e.status).length,
    frameTags: r.references.filter((x) => x.source === 'iframe').length,
    frameDocuments: r.frames.filter((f) => Number.isInteger(f.file)).length,
    stylesheetViolations: r.journal.filter((e) => e.kind === 'policy' && e.tag.startsWith('style-')).length,
    resourceErrors: r.journal.filter((e) => e.kind === 'load').length,
    missing,
  }
}
