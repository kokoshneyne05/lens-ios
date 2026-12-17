// Called in the page world only for display reporting. Page data is untrusted.
const get = (selector, key) => String(document.querySelector(selector)?.[key] || '').slice(0, 2000)
return JSON.stringify({
  standalone: navigator.standalone === true,
  media: matchMedia('(display-mode: standalone)').matches,
  manifest: get('link[rel~="manifest"]', 'href'),
  apple: get('meta[name="apple-mobile-web-app-capable"]', 'content').slice(0, 40),
  icon: get('link[rel~="apple-touch-icon"]', 'href'),
  title: document.title.slice(0, 120),
})
