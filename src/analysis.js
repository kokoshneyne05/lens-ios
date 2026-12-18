import { coverage } from './snapshots.js'
import { packets, csvPackets } from './packets.js'
import { parse } from 'parse5'
import { inspectJS, permissions } from './review.js'
import { sha256 } from '@noble/hashes/sha2.js'
import { bytesToHex } from '@noble/hashes/utils.js'

const encoder = new TextEncoder()
const txt = (s, n = 250) => (typeof s === 'string' ? s.slice(0, n) : '')
const num = (v) => (typeof v === 'number' && Number.isFinite(v) && v >= 0 ? Math.round(v) : null)
const list = (v, limit = 24000) => (Array.isArray(v) ? v.slice(0, limit) : [])
export function cleanURL(s, base) {
  try {
    const u = new URL(s, base || 'https://local.invalid/')
    if (!/^(https?|wss?|ftp):$/.test(u.protocol)) {
      if (/^(blob|data|file|javascript|mailto|tel|about):$/.test(u.protocol) || !u.host) return u.protocol
      return (u.protocol + '//' + u.host + u.pathname).slice(0, 2048)
    }
    return ((u.hostname === 'local.invalid' ? '' : u.origin) + u.pathname).slice(0, 2048)
  } catch {
    return ''
  }
}
export function typeFor(s = '', mime = '') {
  const match = (mime + ' ' + s.split(/[?#]/)[0]).toLowerCase()
  if (/javascript|\.m?js$|\.cjs$/.test(match)) return 'JS'
  if (/\.css$|text\/css/.test(match)) return 'CSS'
  if (/json|\.map$|\.webmanifest$/.test(match)) return 'JSON'
  if (/html|\.htm$/.test(match)) return 'HTML'
  if (/image\/|\.(png|jpe?g|avif|gif|webp|svg|ico)$/.test(match)) return 'IMG'
  if (/font\/|\.(woff2?|ttf|otf)$/.test(match)) return 'FONT'
  return 'TXT'
}
const rules = [
  [
    0,
    'Динамический вызов eval',
    /\beval\s*\(/gi,
    'Проверьте, как формируется строка и откуда приходят её данные.',
  ],
  [
    0,
    'Создание функции из строки',
    /\b(?:new\s+)?Function\s*\(/g,
    'Конструктор может выполнять вычисленный код. Проверьте аргументы.',
  ],
  [
    0,
    'Строковый таймер',
    /\bset(?:Timeout|Interval)\s*\(\s*["'\x60]/gi,
    'Таймер принимает строку с программой.',
  ],
  [
    1,
    'Декодирование данных',
    /\b(?:atob|(?:String\.)?fromCharCode|unescape)\s*\(/gi,
    'Проверьте значение до передачи его другим функциям.',
  ],
  [
    1,
    'Вставка разметки',
    /\b(?:document\.write(?:ln)?\s*\(|(?:inner|outer)HTML\s*=|insertAdjacentHTML\s*\()/gi,
    'Найдите источник подставляемой разметки.',
  ],
  [
    1,
    'Длинная кодированная строка',
    /[A-Za-z0-9+/_-]{280,}={0,2}/g,
    'Возможно, это встроенный ресурс. В декодере можно проверить содержимое.',
  ],
  [
    1,
    'Невидимый iframe',
    /<iframe\b[^>]{0,800}?(?:\bhidden\b|display\s*:\s*none|visibility\s*:\s*hidden|width\s*=\s*["']?0)/gi,
    'Проверьте назначение скрытого фрейма и его адрес.',
  ],
  [
    1,
    'Исполняемая ссылка',
    /\b(?:href|src)\s*=\s*["']?\s*javascript:/gi,
    'Вместо адреса указан фрагмент JavaScript.',
  ],
  [
    2,
    'Регистрация Service Worker',
    /serviceWorker\s*\.\s*register\s*\(/gi,
    'Проверьте область действия и сценарий фонового обработчика.',
  ],
  [
    2,
    'Обращение к хранилищу',
    /\b(?:indexedDB|localStorage|sessionStorage|caches)\s*[.[]/g,
    'Проверьте, какие данные приложение хранит локально.',
  ],
  [
    2,
    'Проверка среды',
    /navigator\.(?:standalone|userAgent|platform|language|maxTouchPoints|geolocation)|\b(?:DeviceMotionEvent|DeviceOrientationEvent)\b|display-mode\s*:/gi,
    'Сравните условия в разделе «Среда».',
  ],
  [2, 'Передача через sendBeacon', /\bsendBeacon\s*\(/gi, 'Проверьте адрес и назначение отправки.'],
]
function signals(file, index, custom) {
  const out = []
  for (const [level, title, pattern, help] of rules) {
    pattern.lastIndex = 0
    const m = pattern.exec(file.text)
    if (!m) continue
    let count = 1
    while (count < 1000 && pattern.exec(file.text)) count++
    if (
      title === 'Длинная кодированная строка' &&
      count === 1 &&
      file.text.slice(Math.max(0, m.index - 22), m.index).toLowerCase() === 'data:video/mp4;base64,'
    ) {
      let known = false
      try {
        known = atob(m[0].slice(0, 24)).slice(4, 8) === 'ftyp'
      } catch {}
      if (known) {
        out.push({
          level: 2,
          title: 'Встроенное видео · MP4',
          offset: m.index,
          count,
          help: 'Метка data:video/mp4 и заголовок ftyp. Это не проверка целостности или безопасности контейнера.',
        })
        continue
      }
    }
    out.push({ level, title, offset: m.index, count, help })
  }
  for (const word of custom) {
    const offset = file.text.indexOf(word)
    if (offset >= 0)
      out.push({
        level: 1,
        title: 'Ваш маркер · ' + word,
        offset,
        count: 1,
        help: 'Найдено точное совпадение с заданной строкой.',
      })
  }
  for (const o of out) {
    let line = 1,
      start = 0,
      next
    while ((next = file.text.indexOf('\n', start)) >= 0 && next < o.offset) {
      line++
      start = next + 1
    }
    Object.assign(o, { file: index, line, column: o.offset - start + 1 })
  }
  return out
}
function markup(file, report) {
  if (file.text.length > 2600000 || (file.text.match(/</g) || []).length > 55000) {
    report.notes.push('Большой документ разобран без дерева элементов.')
    return
  }
  const doc = parse(file.text, { sourceCodeLocationInfo: true })
  const stack = [[doc, 0]]
  let base = file.url || undefined,
    seenBase = false
  while (stack.length) {
    const [n, d] = stack.pop()
    if (n.tagName) {
      const attrs = Object.fromEntries(n.attrs.map((a) => [a.name, a.value]))
      if (
        n.tagName === 'script' &&
        !attrs.src &&
        (!attrs.type || /javascript|module|ecmascript/i.test(attrs.type))
      ) {
        const content = n.childNodes[0]
        if (content?.sourceCodeLocation && content.value)
          inspectJS(
            content.value,
            report.files.length - 1,
            { line: content.sourceCodeLocation.startLine },
            report,
          )
      }
      if (n.tagName === 'base' && attrs.href && !seenBase) {
        try {
          base = new URL(attrs.href, base).href
          seenBase = true
        } catch {}
      }
      const ref = attrs.src || (n.tagName === 'link' && attrs.href) || (n.tagName === 'object' && attrs.data)
      if (ref && report.references.length < 24000) {
        const url = cleanURL(ref, base)
        if (url)
          report.references.push({
            url,
            source: n.tagName,
            kind: 'Ссылка',
            type: typeFor(url, n.tagName === 'script' ? 'javascript' : ''),
          })
      }
      if (report.dom.length < 4000)
        report.dom.push({
          depth: Math.min(d, 18),
          tag: txt(n.tagName, 48),
          attrs: n.attrs
            .slice(0, 16)
            .map((a) => txt(a.name, 50) + '="' + txt(a.value, 120) + '"')
            .join(' '),
          line: n.sourceCodeLocation?.startLine || 1,
          file: report.files.length - 1,
        })
    }
    const children = n.content?.childNodes || n.childNodes || []
    for (let i = children.length - 1; i >= 0; i--) stack.push([children[i], d + (n.tagName ? 1 : 0)])
  }
}
function normalizeStore(s) {
  return {
    databases: list(s?.databases, 50).map((d) => ({
      name: txt(d?.name),
      version: num(d?.version),
      stores: list(d?.stores, 100).map((x) => txt(x)),
      schema: list(d?.schema, 100).map((store) => ({
        name: txt(store?.name),
        indices: list(store?.indices, 32).map((x) => txt(x)),
        count: num(store?.count),
        autoIncrement: store?.autoIncrement === true,
      })),
    })),
    caches: list(s?.caches, 32).map((c) => ({
      name: txt(c?.name),
      total: num(c?.total),
      urls: list(c?.urls, 1000).map((x) => cleanURL(x)),
    })),
    workers: list(s?.workers, 30).map((w) => ({ scope: cleanURL(w?.scope), script: cleanURL(w?.script) })),
    notes: list(s?.notes, 20).map((x) => txt(x)),
  }
}
function resource(r, kind, page = '') {
  const url = r?.url ? cleanURL(r.url) : ''
  const from = r?.from ? cleanURL(r.from) : r?.source === 'navigation' ? '' : page
  let host = '',
    scheme = '',
    cross = null
  try {
    const target = new URL(url)
    host = target.host
    scheme = target.protocol.slice(0, -1)
    if (from && host && target.origin !== 'null') cross = target.origin !== new URL(from).origin
  } catch {}
  return {
    url,
    kind,
    frame: num(r?.frame),
    type: typeFor(url, txt(r?.mime)),
    from,
    host,
    scheme,
    cross,
    protocol: txt(r?.protocol, 60),
    delivery: txt(r?.delivery, 40),
    worker: r?.worker === true,
    redirects: num(r?.redirects),
    dns: num(r?.dns),
    connect: num(r?.connect),
    tls: num(r?.tls),
    wait: num(r?.wait),
    receive: num(r?.receive),
    encoded: num(r?.encoded),
    status: num(r?.status) || null,
    source: txt(r?.source, 40),
    start: num(r?.start),
    duration: num(r?.duration),
    bytes: num(r?.bytes),
    transfer: num(r?.transfer),
  }
}
export function analyze(input, markers = []) {
  const report = {
    kind: input.kind,
    frames: [],
    extended: input.extended === true,
    title: '',
    files: [],
    dom: [],
    findings: [],
    entries: [],
    calls: [],
    packets: [],
    references: [],
    storage: null,
    notes: input.assetNote ? [txt(input.assetNote)] : [],
    journal: [],
    fragments: [],
    userscripts: [],
    conditions: [],
    scannedBlocks: 0,
  }
  const custom = markers
    .map((m) => txt(m, 80).trim())
    .filter(Boolean)
    .slice(0, 10)
  let budget = 12000000
  function add(data) {
    if (typeof data?.text !== 'string') return
    const { text } = data
    if (report.files.length >= 80 || text.length > budget) {
      report.notes.push('Пропущены файлы из-за лимита объёма.')
      return
    }
    budget -= text.length
    const bytes = encoder.encode(text)
    const name = txt(data.name) || 'index.html'
    const type = typeFor(name, txt(data.mime))
    const file = {
      name,
      text,
      type,
      url: data.url ? cleanURL(data.url) : '',
      role: txt(data.role) || 'file',
      ...(num(data.cacheSlot) ? { cacheSlot: num(data.cacheSlot) } : {}),
      hash: bytesToHex(sha256(bytes)),
      size: bytes.length,
    }
    const id = report.files.push(file) - 1
    const meta = permissions(file, id)
    if (meta) report.userscripts.push(meta)
    if (type === 'JS' || meta || file.role === 'decoded') inspectJS(text, id, { line: 1 }, report)
    if (type === 'HTML' || (type === 'TXT' && /^\s*<(?:!doctype|html)/i.test(text))) {
      file.type = 'HTML'
      markup(file, report)
    }
    report.findings.push(...signals(file, id, custom))
    return id
  }
  if (input.kind === 'snapshot') {
    if (
      input.resources?.length > 24000 ||
      input.traffic?.length > 3000 ||
      input.journal?.events?.length > 4000
    )
      report.notes.push(
        'Часть записей не поместилась в отчёт. Пределы · 24 000 запросов, 3 000 вызовов и 4 000 событий.',
      )
    report.title = cleanURL(input.url)
    add({ text: input.html, name: 'DOM.html', role: 'dom', url: input.url })
    report.storage = input.storage ? normalizeStore(input.storage) : null
    report.journal = list(input.journal?.events, 4000).map((e) => ({
      kind: txt(e?.kind, 12),
      frame: num(e?.frame),
      disposition: ['report', 'enforce'].includes(e?.disposition) ? e.disposition : '',
      tag: txt(e?.tag, 60),
      url: e?.url ? cleanURL(e.url) : '',
      ms: num(e?.ms),
      line: num(e?.line),
      length: num(e?.length),
    }))
    if (input.journal?.limited) report.notes.push('Журнал событий ограничен по объёму.')
    for (const f of list(input.frames, 16)) {
      const row = {
        id: num(f?.id),
        parent: num(f?.parent),
        depth: num(f?.depth),
        url: f?.url ? cleanURL(f.url) : '',
        allow: list(f?.allow, 24).map((v) => txt(v, 48)),
        state: txt(f?.state, 24),
        limited: f?.limited === true,
        scripts: num(f?.scripts),
        canvas: num(f?.canvas),
        entries: num(f?.entries),
        observed: num(f?.observed),
        journal: f?.journal === true,
        errors: num(f?.errors),
        isolated: f?.isolated === true,
        secure: f?.secure === true,
      }
      if (typeof f?.html === 'string' && f.html.length > 0) {
        row.file = add({ name: 'Frame-' + row.id + '.html', role: 'frame', text: f.html, url: row.url })
      }
      report.frames.push(row)
    }
    report.entries = list(input.resources, 24000).map((r) => resource(r, 'WebKit', report.title))
    report.calls = list(input.traffic, 3000).map((r) => ({
      ...resource(r, 'API', report.title),
      script: r?.script ? cleanURL(r.script) : '',
      method: txt(r?.method, 16),
      state: txt(r?.state, 20),
      incoming: num(r?.incoming),
      outgoing: num(r?.outgoing),
      closeCode: num(r?.closeCode),
    }))
    for (const f of list(input.cached, 60)) add(f)
    report.notes.push(...list(input.notes, 10).map((x) => txt(x)))
  } else {
    for (const f of list(input.files, 80)) {
      const remaining = 10000 - report.packets.length
      const trace =
        f.role === 'packets'
          ? packets(f.text, remaining)
          : /\.csv$/i.test(f.name)
            ? csvPackets(f.text, remaining)
            : null
      if (trace) {
        for (const row of trace.rows) report.packets.push({ ...row, capture: txt(f.name, 120) })
        if (trace.limited) report.notes.push('Показаны первые 10 000 пакетов.')
        if (!trace.rows.length && remaining) report.notes.push('Не найдены пакеты в файле ' + txt(f.name, 80))
      } else if (/\.har$/i.test(f.name)) {
        let log
        try {
          log = JSON.parse(f.text)?.log
        } catch {}
        if (!Array.isArray(log?.entries)) throw Error('Повреждён HAR. Ожидается массив log.entries.')
        report.kind = 'har'
        const remainingHAR = Math.max(0, 24000 - report.entries.length)
        if (log.entries.length > remainingHAR) report.notes.push('Показаны первые 24 000 запросов HAR.')
        const initial = Date.parse(log.entries[0]?.startedDateTime)
        for (const e of log.entries.slice(0, remainingHAR)) {
          const content = e?.response?.content,
            mime = txt(content?.mimeType),
            url = e?.request?.url ? cleanURL(e.request.url) : ''
          const r = resource(
            {
              url,
              mime,
              status: e?.response?.status,
              bytes: content?.size,
              transfer: e?.response?.bodySize,
              duration: e?.time,
              start: Date.parse(e?.startedDateTime) - initial,
              source: e?.request?.method,
              from: e?._initiator?.url || e?._initiator?.stack?.callFrames?.[0]?.url,
              protocol: e?.response?.httpVersion || e?.request?.httpVersion,
              worker: e?.response?._fromServiceWorker,
              delivery: e?._fromCache ? 'cache' : '',
              dns: e?.timings?.dns,
              connect: e?.timings?.connect,
              tls: e?.timings?.ssl,
              wait: e?.timings?.wait,
              receive: e?.timings?.receive,
            },
            'HAR',
          )
          if (typeof e?.serverIPAddress === 'string' && /^[a-f0-9:.]{2,45}$/i.test(e.serverIPAddress))
            r.serverIP = e.serverIPAddress
          if (Array.isArray(e?._webSocketMessages)) {
            r.incoming = 0
            r.outgoing = 0
            for (const msg of e._webSocketMessages) {
              if (msg?.type === 'send') r.outgoing++
              if (msg?.type === 'receive') r.incoming++
            }
          }
          if (typeof content?.text === 'string' && /text\/|javascript|json|xml|css/i.test(mime)) {
            try {
              const text =
                content.encoding === 'base64'
                  ? new TextDecoder().decode(Uint8Array.from(atob(content.text), (c) => c.charCodeAt(0)))
                  : content.text
              r.file = add({ name: url.split('/').pop() || 'index.html', url, text, mime, role: 'har' })
            } catch {
              report.notes.push('Не удалось прочитать тело ответа HAR.')
            }
          }
          report.entries.push(r)
        }
      } else {
        const id = add(f)
        if (f.url && f.role !== 'dom')
          report.entries.push({
            ...resource({ ...f, bytes: report.files[id]?.size, source: 'GET' }, 'Источник'),
            file: id,
          })
      }
    }
    // Expand only sourcesContent from explicitly imported local version 3 maps.
    // Never resolve the names, sourceRoot or sourceMappingURL over the network.
    for (const f of list(input.files, 30)) {
      if ((f.role && f.role !== 'file') || !/\.map$/i.test(f.name) || typeof f.text !== 'string') continue
      try {
        const map = JSON.parse(f.text)
        if (map?.version !== 3) throw Error()
        let count = 0,
          limited = false
        const parts = Array.isArray(map.sections) ? map.sections.slice(0, 40).map((x) => x?.map) : [map]
        outer: for (const part of parts) {
          if (part?.version !== 3 || !Array.isArray(part.sourcesContent)) continue
          for (const [i, source] of part.sourcesContent.entries()) {
            if (typeof source !== 'string') continue
            if (count >= 40 || budget < source.length || report.files.length >= 80) {
              limited = true
              break outer
            }
            const path = txt(part.sources?.[i], 2000).split(/[?#]/)[0].split(/[\\/]/).pop()
            const name = (path || 'module-' + (count + 1) + '.txt')
              .replace(/[\u0000-\u001f\u007f]/g, '')
              .slice(-150)
            add({ text: source, name, role: 'map' })
            count++
          }
        }
        report.notes.push(
          'Source Map · ' +
            txt(f.name, 80) +
            ' · встроенных исходников открыто ' +
            count +
            (limited ? ' (лимит)' : ''),
        )
      } catch {
        report.notes.push('Не удалось прочитать карту исходников версии 3.')
      }
    }
    report.title = report.files[0]?.url || txt(input.files?.[0]?.name) || 'Локальные данные'
  }
  report.coverage = coverage(report)
  report.findings.sort((a, b) => a.level - b.level)
  report.notes = [...new Set(report.notes)]
  return report
}
export function summary(r) {
  return {
    version: 3,
    extended: r.extended,
    frames: r.frames,
    coverage: r.coverage,
    kind: r.kind,
    files: r.files.map(({ text, ...rest }) => rest),
    findings: r.findings.map(({ file, title, line, column, count, level }) => ({
      file,
      title,
      line,
      column,
      count,
      level,
    })),
    entries: r.entries,
    calls: r.calls,
    packets: r.packets,
    references: r.references,
    storage: r.storage,
    journal: r.journal,
    fragments: r.fragments.map(({ file, line, method }) => ({ file, line, method })),
    userscripts: r.userscripts.map(({ file, rows }) => ({
      file,
      directives: rows.map(({ key, flag }) => ({ key, flag })),
    })),
    notes: r.notes,
  }
}
export async function decode(mode, value) {
  if (value.length > 3000000) throw Error('Для декодера доступно до 3 млн символов.')
  if (mode === 'url') return decodeURIComponent(value.trim())
  if (mode === 'unicode')
    return value.replace(/\\u([\da-f]{4})|\\x([\da-f]{2})/gi, (_, a, b) =>
      String.fromCharCode(parseInt(a || b, 16)),
    )
  if (mode === 'json') return JSON.stringify(JSON.parse(value), null, 2)
  let bytes
  if (mode === 'hex') {
    const hex = value.replace(/\s+/g, '')
    if (!hex || hex.length % 2 || /[^\da-f]/i.test(hex)) throw Error('Нужны пары шестнадцатеричных цифр.')
    bytes = Uint8Array.from(hex.match(/../g), (x) => parseInt(x, 16))
  } else {
    const b64 = value
      .replace(/^data:[^,]*;base64,/i, '')
      .replace(/-/g, '+')
      .replace(/_/g, '/')
    bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))
    if (mode === 'gzip' || mode === 'deflate') {
      const reader = new Blob([bytes]).stream().pipeThrough(new DecompressionStream(mode)).getReader()
      const out = [],
        dec = new TextDecoder('utf-8', { fatal: true })
      let n = 0
      while (true) {
        const { value, done } = await reader.read()
        if (done) break
        if ((n += value.length) > 4000000) {
          reader.cancel().catch(() => {})
          throw Error('Распакованный текст больше 4 МБ.')
        }
        out.push(dec.decode(value, { stream: true }))
      }
      return out.join('') + dec.decode()
    }
  }
  return new TextDecoder('utf-8', { fatal: true }).decode(bytes)
}
