// Body of an configurable display-mode preview in a separate tab.
// No changes to permissions, touch/sensor data, identity or persistence.
const acrossSites = typeof lensAllSites !== 'undefined' && lensAllSites && /^https?:$/.test(location.protocol)
if (self !== top || (!acrossSites && location.origin !== new URL(lensPreviewURL).origin)) return
const display = /\(\s*display-mode\s*:\s*([a-z-]+)\s*\)/gi
const project = (s) =>
  String(s).replace(display, (_, value) =>
    value.toLowerCase() === 'standalone' ? '(min-width: 0px)' : '(min-width: 99999999px)',
  )
try {
  Object.defineProperty(navigator, 'standalone', { configurable: true, value: true })
} catch {}
try {
  const match = window.matchMedia.bind(window)
  window.matchMedia = (query) => match(project(query))
} catch {}
// The lightweight profile leaves all CSS and dynamically inserted sheets untouched.
if (typeof lensLight !== 'undefined' && lensLight) return
const changed = new WeakSet()
const inaccessible = new WeakSet()
let remainingRules = 18000
function inspect(sheet, depth = 0) {
  if (!sheet || depth > 8 || inaccessible.has(sheet)) return
  try {
    if (sheet.media?.mediaText && !changed.has(sheet.media)) {
      const before = sheet.media.mediaText,
        after = project(before)
      if (before !== after) {
        sheet.media.mediaText = after
        changed.add(sheet.media)
      }
    }
    const rules = sheet.cssRules
    if (!rules) return
    for (const rule of rules) {
      if (--remainingRules < 0) return
      if (rule.type === CSSRule.IMPORT_RULE) inspect(rule.styleSheet, depth + 1)
      if (
        rule.type === CSSRule.MEDIA_RULE ||
        rule.type === CSSRule.SUPPORTS_RULE ||
        rule.type === CSSRule.LAYER_BLOCK_RULE
      )
        inspect(rule, depth + 1)
    }
  } catch {
    inaccessible.add(sheet)
  }
}
function scan() {
  for (const sheet of document.styleSheets) inspect(sheet)
}
addEventListener('DOMContentLoaded', scan, { once: true })
addEventListener(
  'load',
  (event) => {
    if (event.target?.localName === 'link') inspect(event.target.sheet)
    else if (event.target === document) scan()
  },
  true,
)
const changes = new MutationObserver((records) => {
  if (remainingRules <= 0) {
    changes.disconnect()
    return
  }
  for (const record of records) {
    if (record.target?.localName === 'style') inspect(record.target.sheet)
    for (const el of record.addedNodes) if (el.localName === 'style') inspect(el.sheet)
  }
})
changes.observe(document, { subtree: true, childList: true })
scan()
