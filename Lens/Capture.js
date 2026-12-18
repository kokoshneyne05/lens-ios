// Body for WKWebView.callAsyncJavaScript, executed only in Lens' isolated world.
// This never reads cookies, form properties, storage values, IndexedDB records or headers.
const safeURL = (value) => {
  try {
    const u = new URL(value, location.href)
    return /^(https?|wss?):$/.test(u.protocol) ? (u.origin + u.pathname).slice(0, 2048) : u.protocol
  } catch {
    return ''
  }
}
const storage = { databases: [], caches: [], workers: [], notes: [] }
const clip = (s) => String(s || '').slice(0, 150)
const notes = []
const journal = globalThis.__lensJournal?.() ?? null
const resources = []
const from = safeURL(location.href)
const span = (start, end) => (start > 0 && end >= start ? Math.round(end - start) : null)
let traffic = null
if (typeof traceEnabled !== 'undefined' && traceEnabled) {
  try {
    const received = JSON.parse(trafficJSON)
    if (!Array.isArray(received.rows)) throw Error()
    traffic = received.rows.slice(0, 3000)
    if (received.limited) notes.push('Лимит журнала API — 3 000 вызовов.')
    if (Array.isArray(received.unavailable) && received.unavailable.length)
      notes.push('Недоступны API: ' + received.unavailable.slice(0, 8).map(clip).join(', '))
  } catch {
    notes.push('Журнал API недоступен. Проверьте расширения и обновите страницу.')
  }
}
const rootEntries = [
  ...performance.getEntriesByType('navigation'),
  ...performance.getEntriesByType('resource'),
]
for (const e of rootEntries.slice(0, 12000)) {
  resources.push({
    url: safeURL(e.name),
    from: e.entryType === 'navigation' ? (document.referrer ? safeURL(document.referrer) : '') : from,
    source: clip(e.initiatorType || e.entryType),
    protocol: clip(e.nextHopProtocol),
    delivery: clip(e.deliveryType),
    worker: e.workerStart > 0,
    redirects: e.redirectCount || null,
    dns: span(e.domainLookupStart, e.domainLookupEnd),
    connect: span(e.connectStart, e.connectEnd),
    tls: span(e.secureConnectionStart, e.connectEnd),
    wait: span(e.requestStart, e.responseStart),
    receive: span(e.responseStart, e.responseEnd),
    encoded: e.encodedBodySize || null,
    duration: Math.round(e.duration),
    start: Math.round(e.startTime),
    status: e.responseStatus || null,
    bytes: e.decodedBodySize || null,
    transfer: e.transferSize || null,
  })
}
if (rootEntries.length > 12000 || journal?.timingFull)
  notes.push('Буфер WebKit заполнен. Показаны первые 12 000 записей главной страницы или меньше.')
// Explicit extended capture. Access only frames readable by the browser's normal same-origin checks.
const extended = typeof frameAudit !== 'undefined' && frameAudit
const frames = []
let frameBudget = 1500000
let frameRows = 12000
let frameLimit = false
const timeBase = performance.timeOrigin
function frameEvents(w, frame, url) {
  const offset = Number.isFinite(w.performance.timeOrigin - timeBase)
    ? w.performance.timeOrigin - timeBase
    : 0
  const records = w.performance.getEntriesByType('resource')
  const rows = records.slice(0, frameRows)
  frameRows -= rows.length
  frame.observed = records.length
  frame.entries = rows.length
  if (rows.length < records.length) frame.limited = true
  for (const entry of rows) {
    resources.push({
      frame: frame.id,
      url: safeURL(entry.name),
      from: url,
      source: clip(entry.initiatorType),
      protocol: clip(entry.nextHopProtocol),
      delivery: clip(entry.deliveryType),
      worker: entry.workerStart > 0,
      start: Math.max(0, Math.round(offset + entry.startTime)),
      duration: Math.round(entry.duration),
      status: entry.responseStatus || null,
      bytes: entry.decodedBodySize || null,
      transfer: entry.transferSize || null,
      encoded: entry.encodedBodySize || null,
      wait: span(entry.requestStart, entry.responseStart),
      receive: span(entry.responseStart, entry.responseEnd),
    })
  }
  const log = w.__lensJournal?.()
  if (log && Array.isArray(log.events)) {
    frame.journal = true
    const problems = log.events.filter(
      (e) =>
        ['error', 'load', 'policy', 'rejection', 'media'].includes(e.kind) ||
        (e.kind === 'graphics' && e.tag !== 'webglcontextrestored'),
    )
    frame.errors = problems.length
    if (log.limited || log.timingFull) frame.limited = true
    if (journal) {
      for (const row of problems) {
        if (journal.events.length >= 4000) {
          journal.limited = true
          break
        }
        journal.events.push({ ...row, frame: frame.id, ms: Math.max(0, Math.round(offset + row.ms)) })
      }
    }
  }
}

function inspectFrames(doc, parent, depth) {
  if (depth > 5) {
    if (doc.querySelector('iframe,frame')) frameLimit = true
    return
  }
  for (const node of doc.querySelectorAll('iframe,frame')) {
    if (frames.length >= 16) {
      frameLimit = true
      return
    }
    const frame = {
      id: frames.length + 1,
      parent,
      depth,
      url: node.src ? safeURL(node.src) : '',
      state: 'unavailable',
      allow: [],
    }
    frames.push(frame)
    frame.allow = (node.getAttribute('allow') || '')
      .split(';')
      .map((s) => s.trim().split(/\s+/)[0])
      .filter((v) => /^[a-z-]{1,48}$/i.test(v))
      .slice(0, 24)
    try {
      const w = node.contentWindow,
        d = node.contentDocument
      if (
        !w ||
        !d ||
        !d.documentElement ||
        w.location.origin !== location.origin ||
        !/^https?:$/.test(w.location.protocol)
      )
        continue
      frame.url = safeURL(w.location.href)
      frame.state = d.readyState
      frame.isolated = w.crossOriginIsolated === true
      frame.secure = w.isSecureContext === true
      frame.canvas = d.getElementsByTagName('canvas').length
      frame.scripts = d.scripts.length
      frameEvents(w, frame, frame.url)
      if (frameHTML && frameBudget > 0 && d.getElementsByTagName('*').length <= 18000) {
        const text = copyHTML(d, true)
        frame.html = text.slice(0, Math.min(frameBudget, 750000))
        frameBudget -= frame.html.length
        if (frame.html.length !== text.length) frame.limited = true
      } else if (frameHTML) frame.limited = true
      inspectFrames(d, frame.id, depth + 1)
    } catch {
      frame.limited = true
    }
  }
}
function copyHTML(source, minimize) {
  const inert = document.implementation.createHTMLDocument('')
  const root = inert.importNode(source.documentElement, true)
  root.querySelectorAll('[data-lens-ui]').forEach((node) => node.remove())
  for (const n of root.querySelectorAll(
    "input,textarea,option,button,meta[name*='token' i],meta[name*='csrf' i],iframe",
  )) {
    for (const a of ['value', 'checked', 'selected', 'content', 'srcdoc']) n.removeAttribute(a)
    if (n.localName === 'textarea') n.textContent = ''
  }
  if (minimize) {
    for (const n of root.querySelectorAll('*')) {
      for (const attr of Array.from(n.attributes)) {
        const key = attr.name.toLowerCase()
        if (
          key === 'nonce' ||
          key === 'srcset' ||
          key === 'ping' ||
          key === 'srcdoc' ||
          key.startsWith('data-') ||
          /token|secret|password|sessionid/i.test(key)
        ) {
          n.removeAttribute(attr.name)
        } else if (['href', 'src', 'action', 'formaction', 'poster', 'xlink:href', 'data'].includes(key)) {
          try {
            const u = new URL(attr.value, source.baseURI)
            if (/^https?:$/.test(u.protocol)) n.setAttribute(attr.name, safeURL(u.href))
            else if (u.protocol !== 'data:') n.setAttribute(attr.name, u.protocol)
          } catch {
            n.removeAttribute(attr.name)
          }
        }
      }
    }
    for (const n of root.querySelectorAll('[contenteditable], [autocomplete], template')) {
      if (n.localName === 'template') n.remove()
      else if (n.hasAttribute('contenteditable')) n.textContent = ''
    }
  }
  return root.outerHTML
}
const refreshOnly = typeof networkOnly !== 'undefined' && networkOnly
const frameHTML = extended && !refreshOnly && !(typeof quickCode !== 'undefined' && quickCode)
if (extended) {
  inspectFrames(document, 0, 1)
  if (frames.some((f) => f.limited))
    notes.push('Часть записей или HTML фреймов не поместилась. Проверьте «Состав снимка».')
  if (frameLimit) notes.push('Предел вложенных документов — 16 фреймов и 5 уровней.')
}
if (refreshOnly) return JSON.stringify({ resources, traffic, journal, notes, frames })
const raw = copyHTML(document, extended)
if (typeof onlyHTML !== 'undefined' && onlyHTML) return raw.length > 2500000 ? '' : raw
const html = raw.slice(0, 2500000)
if (raw.length > html.length) notes.push('DOM обрезан до 2,5 млн символов.')
const cached = []
let budget = 6000000
let pathBudget = 6000
let stopped = false
let skipped = 0
async function inspectDB(d) {
  const item = { name: clip(d.name), version: d.version, stores: [], schema: [] }
  storage.databases.push(item)
  if (typeof d.name !== 'string') return
  await new Promise((resolve) => {
    let expired = false
    const finish = () => {
      expired = true
      clearTimeout(timer)
      resolve()
    }
    const timer = setTimeout(() => {
      storage.notes.push('Для части баз истекло время чтения схемы.')
      finish()
    }, 500)
    const request = indexedDB.open(d.name)
    request.onupgradeneeded = () => request.transaction.abort()
    request.onerror = finish
    request.onsuccess = () => {
      const db = request.result
      try {
        const names = Array.from(db.objectStoreNames).slice(0, 100)
        if (expired || !names.length) {
          finish()
          return
        }
        item.stores = names.map(clip)
        const tx = db.transaction(names, 'readonly')
        tx.oncomplete = finish
        tx.onabort = finish
        for (const name of names) {
          const objectStore = tx.objectStore(name)
          const indices = Array.from(objectStore.indexNames).slice(0, 32).map(clip)
          const meta = { name: clip(name), indices, count: null, autoIncrement: objectStore.autoIncrement }
          item.schema.push(meta)
          const count = objectStore.count()
          count.onsuccess = () => {
            if (!expired) meta.count = count.result
          }
        }
      } catch {
        finish()
      } finally {
        db.close()
      }
    }
  })
}
async function inspectCache(name) {
  const cache = await caches.open(name)
  const keys = await cache.keys()
  const item = { name: clip(name), total: keys.length, urls: [] }
  const visible = keys.slice(0, Math.min(1000, pathBudget))
  pathBudget -= visible.length
  if (keys.length > visible.length) storage.notes.push('Показана часть путей кэша «' + item.name + '».')
  storage.caches.push(item)
  for (const key of visible) item.urls.push(safeURL(key.url))
  if (!includeCache) return
  // Prefer code named by this page or its readable child resources.
  const observed = new Set(resources.map((r) => r.url))
  const candidates = visible
    .filter(
      (key) =>
        new URL(key.url).origin === location.origin &&
        /\.(?:m?js|css|html?)$/i.test(new URL(key.url).pathname),
    )
    .map((key) => ({ key, priority: observed.has(safeURL(key.url)) ? 0 : 1 }))
    .sort((a, b) => a.priority - b.priority)
  for (const { key } of candidates) {
    if (stopped) break
    const url = safeURL(key.url)
    if (budget <= 0 || cached.length >= 60) {
      skipped++
      continue
    }
    const response = await cache.match(key)
    if (
      !response?.ok ||
      response.type === 'opaque' ||
      response.type === 'opaqueredirect' ||
      (response.url && new URL(response.url).origin !== location.origin) ||
      !response.body ||
      !/(?:javascript|text\/css|text\/html)/i.test(response.headers.get('content-type') || '')
    )
      continue
    const reader = response.body.getReader()
    const decoder = new TextDecoder()
    let text = '',
      size = 0,
      done = false
    try {
      while (!stopped && size <= Math.min(budget, 1500000)) {
        const chunk = await reader.read()
        if (chunk.done) {
          done = true
          break
        }
        size += chunk.value.length
        if (size <= Math.min(budget, 1500000)) text += decoder.decode(chunk.value, { stream: true })
      }
    } finally {
      if (!done) reader.cancel().catch(() => {})
    }
    if (done) {
      budget -= size
      cached.push({
        ...(frameHTML ? { cacheSlot: storage.caches.length } : {}),
        url,
        name: url.split('/').pop(),
        text: text + decoder.decode(),
        role: 'cache',
      })
    } else skipped++
  }
}
async function guarded(label, work) {
  try {
    await work()
  } catch {
    storage.notes.push(label + ' недоступно в этой вкладке.')
  }
}
const tasks =
  typeof quickCode !== 'undefined' && quickCode
    ? []
    : [
        guarded('IndexedDB', async () => {
          const databases = await indexedDB.databases()
          if (databases.length > 50) storage.notes.push('Показаны первые 50 баз IndexedDB.')
          for (const d of databases.slice(0, 50)) {
            if (stopped) break
            await inspectDB(d)
          }
        }),
        guarded('Cache Storage', async () => {
          const names = await caches.keys()
          if (names.length > 32) storage.notes.push('Показаны первые 32 кэша.')
          for (const name of names.slice(0, 32)) {
            if (stopped) break
            await inspectCache(name)
          }
        }),
        guarded('Service Worker', async () => {
          for (const reg of (await navigator.serviceWorker.getRegistrations()).slice(0, 30))
            storage.workers.push({
              scope: safeURL(reg.scope),
              script: safeURL(reg.active?.scriptURL || reg.scope),
            })
        }),
      ]
if (
  await Promise.race([
    Promise.all(tasks).then(() => false),
    new Promise((r) => setTimeout(() => r(true), 8000)),
  ])
)
  storage.notes.push('Лимит ожидания 8 с. Данные хранилищ могут быть неполными.')
stopped = true
if (skipped) storage.notes.push('Из-за размера или числа файлов пропущено текстов кэша · ' + skipped)
if (tasks.length && !includeCache) storage.notes.push('Чтение кода из Cache Storage выключено.')
return JSON.stringify({
  kind: 'snapshot',
  extended: frameHTML,
  frames,
  url: safeURL(location.href),
  html,
  resources,
  traffic,
  journal,
  storage: tasks.length ? storage : null,
  cached,
  notes,
})
