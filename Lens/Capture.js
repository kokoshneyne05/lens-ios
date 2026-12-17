// Body for WKWebView.callAsyncJavaScript, executed only in Lens' isolated world.
// This never reads cookies, form properties, storage values, IndexedDB records or headers.
const safeURL = (value) => {
  try {
    const u = new URL(value, location.href)
    return /^https?:$/.test(u.protocol) ? (u.origin + u.pathname).slice(0, 2048) : u.protocol
  } catch {
    return ''
  }
}
const storage = { databases: [], caches: [], workers: [], notes: [] }
const clip = (s) => String(s || '').slice(0, 150)
const notes = []
const journal = globalThis.__lensJournal?.() ?? null
const resources = []
for (const e of [
  ...performance.getEntriesByType('navigation'),
  ...performance.getEntriesByType('resource'),
].slice(0, 1500)) {
  resources.push({
    url: safeURL(e.name),
    source: clip(e.initiatorType),
    duration: Math.round(e.duration),
    start: Math.round(e.startTime),
    status: e.responseStatus || null,
    bytes: e.decodedBodySize || null,
    transfer: e.transferSize || null,
  })
}
if (resources.length === 1500) notes.push('Показаны первые 1 500 записей WebKit.')
// Use an inert document so copying nodes cannot trigger additional resource loads.
const inert = document.implementation.createHTMLDocument('')
const root = inert.importNode(document.documentElement, true)
root.querySelectorAll('[data-lens-ui]').forEach((node) => node.remove())
for (const n of root.querySelectorAll("input,textarea,option,meta[name*='token' i],iframe")) {
  for (const a of ['value', 'checked', 'selected', 'content', 'srcdoc']) n.removeAttribute(a)
  if (n.localName === 'textarea') n.textContent = ''
}
const raw = root.outerHTML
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
  url: safeURL(location.href),
  html,
  resources,
  journal,
  storage: tasks.length ? storage : null,
  cached,
  notes,
})
