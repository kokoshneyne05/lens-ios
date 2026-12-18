// Optional main-window instrumentation. Never expose a native bridge here.
// Keep calls separate from Resource Timing: a call does not prove delivery.
const rows = []
const unavailable = []
let limited = false
const stringify = JSON.stringify.bind(JSON)
const now = performance.now.bind(performance)
const parseURL = URL
function path(value) {
  try {
    if (value instanceof Request) value = value.url
    if (typeof value !== 'string' && !(value instanceof parseURL)) return ''
    const url = new parseURL(value, document.baseURI)
    return /^(https?|wss?):$/.test(url.protocol) ? (url.origin + url.pathname).slice(0, 900) : url.protocol
  } catch {
    return ''
  }
}
function begin(source, value, method = '') {
  if (rows.length >= 3000) {
    limited = true
    return
  }
  const row = {
    source,
    url: path(value),
    from: path(location.href),
    script: document.currentScript?.src ? path(document.currentScript.src) : '',
    method: typeof method === 'string' && /^[a-z]{1,16}$/i.test(method) ? method.toUpperCase() : '',
    start: Math.round(now()),
    state: 'call',
  }
  rows.push(row)
  return row
}
function replace(object, key, handler) {
  try {
    if (!object || typeof object[key] !== 'function') throw Error()
    const proxy = new Proxy(object[key], handler)
    object[key] = proxy
    if (object[key] !== proxy) throw Error()
  } catch {
    unavailable.push(key)
  }
}
function wrap(object, key, before, after) {
  replace(object, key, {
    apply(fn, receiver, args) {
      let row
      try {
        row = before(receiver, args)
      } catch {}
      let result
      try {
        result = Reflect.apply(fn, receiver, args)
      } catch (err) {
        if (row) row.state = 'error'
        throw err
      }
      try {
        after?.(receiver, args, result, row)
      } catch {}
      return result
    },
  })
}
if (lensTraffic.includes('calls')) {
  wrap(window, 'fetch', (_, [input, init]) => {
    // Don't evaluate a site's method getter twice.
    const method = init && Object.getOwnPropertyDescriptor(init, 'method')
    return begin('fetch', input, method ? method.value : input instanceof Request ? input.method : 'GET')
  })
  wrap(
    Navigator.prototype,
    'sendBeacon',
    (_, [url]) => begin('beacon', url, 'POST'),
    (_, args, ok, row) => {
      if (row) row.state = ok ? 'queued' : 'rejected'
    },
  )
  const pending = new WeakMap()
  wrap(
    XMLHttpRequest.prototype,
    'open',
    () => {},
    (xhr, [method, url]) => {
      pending.set(xhr, { method, url: path(url) })
    },
  )
  wrap(XMLHttpRequest.prototype, 'send', (xhr) => {
    const meta = pending.get(xhr)
    if (!meta) return
    const row = begin('XHR', meta.url, meta.method)
    if (row)
      xhr.addEventListener(
        'loadend',
        () => {
          row.duration = Math.round(now() - row.start)
          row.status = xhr.status
          row.state = xhr.status ? 'done' : 'failed'
        },
        { once: true },
      )
    return row
  })
}
if (lensTraffic.includes('streams')) {
  const sockets = new WeakMap()
  for (const name of ['WebSocket', 'EventSource', 'WebTransport']) {
    replace(window, name, {
      construct(fn, args, target) {
        let connection
        try {
          connection = Reflect.construct(fn, args, target)
        } catch (err) {
          try {
            const row = begin(name, args[0])
            if (row) row.state = 'error'
          } catch {}
          throw err
        }
        try {
          const row = begin(name, connection.url || args[0])
          if (!row || name === 'WebTransport') return connection
          row.state = 'connecting'
          row.incoming = 0
          sockets.set(connection, row)
          if (name === 'WebSocket') {
            row.outgoing = 0
          }
          connection.addEventListener('message', () => {
            row.incoming++
          })
          connection.addEventListener('open', () => {
            row.state = 'open'
          })
          connection.addEventListener('error', () => {
            row.state = 'error'
          })
          connection.addEventListener('close', (e) => {
            row.state = 'closed'
            row.closeCode = e.code
            row.duration = Math.round(now() - row.start)
          })
        } catch {}
        return connection
      },
    })
  }
  wrap(
    window.WebSocket?.prototype,
    'send',
    () => {},
    (ws) => {
      const row = sockets.get(ws)
      if (row && ws.readyState === 1) row.outgoing++
    },
  )
  if (window.EventSource) {
    // EventSource.close() has no close event.
    wrap(
      EventSource.prototype,
      'close',
      () => {},
      (source) => {
        const row = sockets.get(source)
        if (row) {
          row.state = 'closed'
          row.duration = Math.round(now() - row.start)
        }
      },
    )
  }
}
Object.defineProperty(globalThis, '__lensTraffic', {
  value: () => stringify({ rows, limited, unavailable }),
})
