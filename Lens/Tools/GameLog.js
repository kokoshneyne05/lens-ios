// Isolated WKContentWorld. Read only completed timings already visible to this page.
const clean = (value) => {
  try {
    const u = new URL(value)
    return /^https?:$/.test(u.protocol) ? (u.origin + u.pathname).slice(0, 1000) : u.protocol
  } catch {
    return ''
  }
}
const timeBase = (p) => p.timeOrigin || Math.round(Date.now() - p.now())
if (begin || !globalThis.__lensGameMark || globalThis.__lensGameMark.session !== session) {
  globalThis.__lensGameMark = { session, start: begin ? timeBase(performance) + performance.now() : 0 }
}
const start = globalThis.__lensGameMark.start
const resources = []
const revisions = {}
let limited = false,
  examined = 0
function collect(win, slot, depth) {
  if (++examined > 40 || depth > 5 || resources.length >= 24000) {
    limited = true
    return
  }
  try {
    if (win.location.origin !== location.origin) return
    const page = clean(win.location.href)
    const p = win.performance,
      origin = timeBase(p)
    if (begin) {
      try {
        p.setResourceTimingBufferSize(12000)
      } catch {}
    } else {
      const entries = p.getEntriesByType('resource')
      const frame = documentKey + '-' + slot + '-' + origin
      if (entries.length >= 12000 || win.__lensJournal?.().timingFull) limited = true
      const last = entries.at(-1)
      // An acknowledged unchanged frame need not cross the Swift bridge again.
      const revision = entries.length + ':' + last?.startTime + ':' + last?.responseEnd
      revisions[frame] = revision
      if (typeof acknowledged === 'undefined' || acknowledged[frame] !== revision) {
        const repeats = new Map()
        for (const e of entries.slice(-12000)) {
          if (origin + e.startTime < start) continue
          if (resources.length === 24000) {
            limited = true
            break
          }
          const url = clean(e.name)
          const base = e.startTime + '-' + e.responseEnd
          const index = repeats.get(base) || 0
          repeats.set(base, index + 1)
          resources.push({
            id: frame + '-' + base + '-' + index,
            page,
            url,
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
      }
    }
    for (let i = 0; i < win.frames.length; i++) {
      if (examined >= 40) {
        limited = true
        break
      }
      collect(win.frames[i], slot + '.' + i, depth + 1)
    }
  } catch {}
}
collect(window, '0', 0)
return begin ? true : JSON.stringify({ resources, limited, revisions })
