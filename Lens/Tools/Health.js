// On demand in the isolated world. No network, URLs, request bodies or identity data.
const events = globalThis.__lensJournal?.().events ?? []
const entries = performance.getEntriesByType('resource').slice(-12000)
const errors = events.filter(
  (e) =>
    ['error', 'load', 'policy', 'rejection', 'media'].includes(e.kind) ||
    (e.kind === 'graphics' && e.tag !== 'webglcontextrestored'),
)
const last = entries.at(-1)
return JSON.stringify({
  ready: String(document.readyState),
  resources: entries.length,
  httpErrors: entries.filter((e) => e.responseStatus >= 400).length,
  failures: errors.length,
  journal: !!globalThis.__lensJournal,
  canvases: document.getElementsByTagName('canvas').length,
  frames: document.getElementsByTagName('iframe').length,
  wasm: typeof WebAssembly !== 'undefined',
  webgl2: typeof WebGL2RenderingContext !== 'undefined',
  isolated: globalThis.crossOriginIsolated === true,
  secure: globalThis.isSecureContext === true,
  lastSeconds: last ? Math.max(0, Math.round((performance.now() - last.responseEnd) / 1000)) : null,
})
