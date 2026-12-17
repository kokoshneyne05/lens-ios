// Trusted visual extensions. The selection is configured by the native UI.
;(() => {
  if (globalThis.__lensModules) return
  let sheet = null,
    tag = null
  const css = {
    layout:
      'body *:not([data-lens-ui]) {outline:1px solid #2dbad990!important;outline-offset:-1px!important}',
    frames:
      'iframe,object,embed {outline:3px dashed #ff983b!important;outline-offset:-3px!important} form{outline:3px solid #21b7ba!important;outline-offset:-3px!important}input[type=password]{outline:3px solid #ac63f8!important;outline-offset:-3px!important}',
    accessibility:
      'img:not([alt]), button:empty:not([aria-label]):not([aria-labelledby]),input:not([id]):not([aria-label]):not([aria-labelledby]):not([type=hidden]) {outline:3px solid #ef4476!important;outline-offset:-3px!important}',
    links:
      'a[href^="http"],a[href^="//"] {text-decoration:underline double #ffb72b!important} a[target="_blank"]{outline:2px dashed #ffb72b!important}',
    motion:
      'html,body,body *,body *::before,body *::after{animation-play-state:paused!important;transition:none!important;scroll-behavior:auto!important}',
    contrast: 'img, video, picture, canvas, svg{filter:grayscale(100%)!important}',
    reading:
      'body:is(body) :is(p,li,blockquote,article,main){font-size:max(17px,1em)!important;line-height:1.75!important;letter-spacing:.015em!important;max-width:72ch!important;overflow-wrap:anywhere!important}',
    images: 'body img,body video,body picture {visibility:hidden!important}',
  }
  function apply(keys) {
    const source = Object.keys(css)
      .filter((key) => keys.includes(key))
      .map((key) => css[key])
      .join('\n')
    try {
      if (!sheet) sheet = new CSSStyleSheet()
      sheet.replaceSync(source)
      const other = document.adoptedStyleSheets.filter((s) => s !== sheet)
      document.adoptedStyleSheets = source ? [...other, sheet] : other
    } catch {
      if (!document.documentElement) return
      if (!tag) {
        tag = document.createElement('style')
        tag.setAttribute('data-lens-ui', 'styles')
      }
      if (!source) {
        tag.remove()
        return
      }
      tag.textContent = source
      ;(document.head || document.documentElement).append(tag)
    }
  }
  Object.defineProperty(globalThis, '__lensModules', { value: apply })
})()
