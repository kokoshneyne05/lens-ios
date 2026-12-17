// ==UserScript==
// @name Lens · Изображения без описания
// @version 1.0
// @match https://example.com/*
// @grant none
// @run-at document-end
// ==/UserScript==
(() => {
  const images = document.querySelectorAll('img:not([alt])')
  for (const image of images) image.style.outline = '3px solid orange'
  const note = document.createElement('p')
  note.textContent = 'Lens · Изображений без атрибута alt — ' + images.length
  note.style.cssText = 'background:#10232b;color:#69f1ca;padding:12px;font:16px system-ui'
  document.body.prepend(note)
})()
