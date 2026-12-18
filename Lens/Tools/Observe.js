// Document-start observer in a private WKContentWorld. No access to the native bridge.
;(() => {
  try {
    performance.setResourceTimingBufferSize(12000)
  } catch {}
  let timingFull = false
  performance.addEventListener?.('resourcetimingbufferfull', () => {
    timingFull = true
  })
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
  function record(kind, tag, url, line = 0, length = 0, disposition = '') {
    if (events.length >= 4000) {
      omitted++
      return
    }
    events.push({
      kind,
      tag,
      ...(disposition ? { disposition } : {}),
      url: path(url),
      line,
      length,
      ms: Math.round(performance.now()),
    })
  }
  function observeNode(node, kind) {
    if (!types.has(node.localName)) return
    const raw = node.getAttribute(node.localName === 'object' ? 'data' : 'src')
    const length = node.localName === 'script' && !raw ? node.textContent.length : 0
    record(kind, node.localName, raw, 0, length)
  }
  const watcher = new MutationObserver((batch) => {
    for (const change of batch) {
      if (++examined > 120000 || events.length >= 4000) {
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
          if (++examined > 120000 || events.length >= 4000) {
            omitted++
            watcher.disconnect()
            return
          }
          if (node.nodeType !== 1) continue
          observeNode(node, kind)
          if (node.firstElementChild && !types.has(node.localName)) {
            for (const child of node.querySelectorAll('script,iframe,object,embed')) {
              if (events.length >= 4000) break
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
      0,
      e.disposition === 'enforce' ? 'enforce' : e.disposition === 'report' ? 'report' : '',
    )
  })
  // Never store exception messages, stacks, rejected objects, or graphics driver strings.
  function category(error, fallback) {
    try {
      const names = [
        'TypeError',
        'SyntaxError',
        'RangeError',
        'ReferenceError',
        'AbortError',
        'CompileError',
        'LinkError',
        'RuntimeError',
        'SecurityError',
        'NotAllowedError',
        'NotSupportedError',
        'NetworkError',
        'QuotaExceededError',
        'InvalidStateError',
      ]
      const name = error?.name
      if (names.includes(name)) return name
    } catch {}
    return fallback
  }
  addEventListener(
    'error',
    (e) => {
      if (e instanceof ErrorEvent) record('error', category(e.error, 'JS'), e.filename, e.lineno)
      else if (e.target instanceof HTMLMediaElement) {
        const cause = ['unknown', 'aborted', 'network', 'decode', 'unsupported'][e.target.error?.code || 0]
        record('media', e.target.localName + ' · ' + (cause || 'unknown'), e.target.currentSrc)
      } else if (e.target?.localName)
        record('load', e.target.localName, e.target.getAttribute('src') || e.target.getAttribute('href'))
    },
    true,
  )
  addEventListener('unhandledrejection', (e) => record('rejection', category(e.reason, 'Promise'), ''))
  for (const type of ['webglcontextcreationerror', 'webglcontextlost', 'webglcontextrestored']) {
    addEventListener(
      type,
      (e) => {
        if (e.target instanceof HTMLCanvasElement) record('graphics', type, '')
      },
      true,
    )
  }
  Object.defineProperty(globalThis, '__lensJournal', {
    value: () => ({ events: events.slice(), limited: omitted > 0, timingFull }),
  })
})()
