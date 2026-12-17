// Isolated WKContentWorld. Record accessible Resource Timing, never replay a request.
const clean = value => {
  try {
    const u = new URL(value)
    return /^https?:$/.test(u.protocol) ? (u.origin + u.pathname).slice(0, 1000) : u.protocol
  } catch { return '' }
}
const timeBase = p => p.timeOrigin || Math.round(Date.now() - p.now())
if (!globalThis.__lensGameMark || globalThis.__lensGameMark.session !== session) {
  globalThis.__lensGameMark = { session, start: begin ? timeBase(performance) + performance.now() : 0 }
}
if (begin) return true
const start = globalThis.__lensGameMark.start
const resources = []
let limited = false, examined = 0
function collect(win, slot, depth) {
  if (++examined > 40 || depth > 5 || resources.length >= 1500) {
    limited = true
    return
  }
  try {
    // Access to cross-origin child windows is intentionally left to WebKit.
    const page = clean(win.location.href)
    const p = win.performance, origin = timeBase(p)
    const entries = p.getEntriesByType('resource')
    if (entries.length >= 1500) limited = true
    for (const [index, e] of entries.slice(0, 1500).entries()) {
      if (origin + e.startTime < start) continue
      if (resources.length === 1500) { limited = true; break }
      resources.push({
        id: documentKey + '-' + slot + '-' + origin + '-' + index + '-' + e.startTime,
        page,
        url: clean(e.name),
        source: e.initiatorType || 'resource',
        transport: e.nextHopProtocol || '',
        delivery: e.deliveryType || '',
        worker: e.workerStart > 0,
        bytes: e.decodedBodySize || null,
        transferred: e.transferSize || null,
        status: e.responseStatus || null,
        duration: Math.round(e.duration),
        timestamp: Math.round(origin + e.startTime),
      })
    }
    for (let i = 0; i < win.frames.length; i++) {
      if (examined >= 40) { limited = true; break }
      collect(win.frames[i], slot + '.' + i, depth + 1)
    }
  } catch {}
}
collect(window, '0', 0)
return JSON.stringify({resources, limited})
