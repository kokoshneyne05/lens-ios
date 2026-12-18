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
    traffic = received.rows.slice(0, 500)
    if (received.limited) notes.push('Лимит журнала API — 500 вызовов.')
    if (Array.isArray(received.unavailable) && received.unavailable.length)
      notes.push('Недоступны API: ' + received.unavailable.slice(0, 8).map(clip).join(', '))
  } catch {
    notes.push('Журнал API недоступен. Проверьте расширения и обновите страницу.')
  }
}
for (const e of [
  ...performance.getEntriesByType('navigation'),
  ...performance.getEntriesByType('resource'),
].slice(0, 1500)) {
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
if (resources.length === 1500) notes.push('Показаны первые 1 500 записей WebKit.')
// Explicit extended capture. Access only frames readable by the browser's normal same-origin checks.
const extended = typeof frameAudit !== 'undefined' && frameAudit
const frames = []
let frameBudget = 1500000
let frameRows = 1200
let frameLimit = false
const timeBase = performance.timeOrigin
function frameEvents(w, frame, url) {
  const offset = Number.isFinite(w.performance.timeOrigin - timeBase)
    ? w.performance.timeOrigin - timeBase
    : 0
  const records = w.performance.getEntriesByType('resource')
  const rows = records.slice(0, Math.min(500, frameRows))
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
    if (log.limited) frame.limited = true
    if (journal) {
      for (const row of problems) {
        if (journal.events.length >= 400) {
          journal.limited = true
          break
        }
        journal.events.push({ ...row, frame: frame.id, ms: Math.max(0, Math.round(offset + row.ms)) })
      }
    }
  }
}

function inspectFrames(doc, parent, depth) {
  if (depth > 3) {
    if (doc.querySelector('iframe,frame')) frameLimit = true
    return
  }
  for (const node of doc.querySelectorAll('iframe,frame')) {
    if (frames.length >= 8) {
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
  if (frameLimit) notes.push('Предел вложенных документов — 8 фреймов и 3 уровня.')
}
if (refreshOnly) return JSON.stringify({ resources, traffic, journal, notes, frames })
const raw = copyHTML(document, extended)
if (typeof onlyHTML !== 'undefined' && onlyHTML) return raw.length > 2500000 ? '' : raw
const html = raw.slice(0, 2500000)
if (raw.length > html.length) notes.push('DOM обрезан до 2,5 млн символов.')
const cached = []
let budget = 1500000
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
        const names = Array.from(db.objectStoreNames).slice(0, 50)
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
          const indices = Array.from(objectStore.indexNames).slice(0, 12).map(clip)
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
  storage.caches.push(item)
  for (const key of keys.slice(0, 60)) {
    const url = safeURL(key.url)
    item.urls.push(url)
    if (
      !includeCache ||
      budget <= 0 ||
      cached.length >= 15 ||
      new URL(key.url).origin !== location.origin ||
      !/\.(?:m?js|css|html?)$/i.test(new URL(key.url).pathname)
    )
      continue
    const response = await cache.match(key)
    if (
      !response?.ok ||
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
      while (size <= Math.min(budget, 500000)) {
        const chunk = await reader.read()
        if (chunk.done) {
          done = true
          break
        }
        size += chunk.value.length
        if (size <= Math.min(budget, 500000)) text += decoder.decode(chunk.value, { stream: true })
      }
    } finally {
      if (!done) reader.cancel().catch(() => {})
    }
    if (done) {
      budget -= size
      cached.push({ url, name: url.split('/').pop(), text: text + decoder.decode(), role: 'cache' })
    } else storage.notes.push('Крупный объект кэша пропущен.')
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
          for (const d of databases.slice(0, 20)) await inspectDB(d)
        }),
        guarded('Cache Storage', async () => {
          for (const name of (await caches.keys()).slice(0, 12)) await inspectCache(name)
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
    new Promise((r) => setTimeout(() => r(true), 3000)),
  ])
)
  storage.notes.push('Лимит ожидания 3 с. Данные хранилищ могут быть неполными.')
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
