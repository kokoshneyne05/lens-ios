// Document-start observer in a private WKContentWorld. No access to the native bridge.
;(() => {
  try {
    performance.setResourceTimingBufferSize(1500)
  } catch {}
  const events = []
  const types = new Set(['script', 'iframe', 'object', 'embed'])
  let omitted = 0,
    examined = 0
  function path(raw) {
    if (!raw) return ''
    try {
      const url = new URL(raw, document.baseURI)
      return /^https?:$/.test(url.protocol) ? (url.origin + url.pathname).slice(0, 1000) : url.protocol
    } catch {
      return ''
    }
  }
  function record(kind, tag, url, line = 0, length = 0) {
    if (events.length >= 400) {
      omitted++
      return
    }
    events.push({ kind, tag, url: path(url), line, length, ms: Math.round(performance.now()) })
  }
  function observeNode(node, kind) {
    if (!types.has(node.localName)) return
    const raw = node.getAttribute(node.localName === 'object' ? 'data' : 'src')
    const length = node.localName === 'script' && !raw ? node.textContent.length : 0
    record(kind, node.localName, raw, 0, length)
  }
  const watcher = new MutationObserver((batch) => {
    for (const change of batch) {
      if (++examined > 30000 || events.length >= 400) {
        omitted++
        watcher.disconnect()
        return
      }
      if (change.type === 'attributes') {
        observeNode(change.target, 'change')
        continue
      }
      for (const [kind, nodes] of [
        ['add', change.addedNodes],
        ['remove', change.removedNodes],
      ]) {
        for (const node of nodes) {
          if (++examined > 30000 || events.length >= 400) {
            omitted++
            watcher.disconnect()
            return
          }
          if (node.nodeType !== 1) continue
          observeNode(node, kind)
          if (node.firstElementChild && !types.has(node.localName)) {
            for (const child of node.querySelectorAll('script,iframe,object,embed')) {
              if (events.length >= 400) break
              observeNode(child, kind)
            }
          }
        }
      }
    }
  })
  watcher.observe(document, {
    subtree: true,
    childList: true,
    attributes: true,
    attributeFilter: ['src', 'data', 'srcdoc'],
  })
  addEventListener('securitypolicyviolation', (e) => {
    const directive = /^[a-z-]{1,60}$/.test(e.effectiveDirective) ? e.effectiveDirective : 'CSP'
    record(
      'policy',
      directive,
      /^(https?:|blob:|data:)/i.test(e.blockedURI) ? e.blockedURI : '',
      e.lineNumber,
    )
  })
  addEventListener(
    'error',
    (e) => {
      if (e instanceof ErrorEvent) record('error', 'JS', e.filename, e.lineno)
      else if (e.target?.localName)
        record('load', e.target.localName, e.target.getAttribute('src') || e.target.getAttribute('href'))
    },
    true,
  )
  addEventListener('unhandledrejection', () => record('rejection', 'Promise', ''))
  Object.defineProperty(globalThis, '__lensJournal', {
    value: () => ({ events: events.slice(), limited: omitted > 0 }),
  })
})()
