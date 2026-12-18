import { readAssets } from './assets.js'
import { readSnapshot } from './snapshots.js'
import { compare, searchFiles } from './compare.js'
import { analyze, decode } from './analysis.js'
import beautify from 'js-beautify/js/lib/beautifier.js'
import hljs from 'highlight.js/lib/core'
import js from 'highlight.js/lib/languages/javascript'
import css from 'highlight.js/lib/languages/css'
import html from 'highlight.js/lib/languages/xml'
import json from 'highlight.js/lib/languages/json'
for (const [type, def] of Object.entries({ JS: js, HTML: html, CSS: css, JSON: json }))
  hljs.registerLanguage(type.toLowerCase(), def)
self.onmessage = async ({ data: d }) => {
  try {
    let result
    if (d.cmd === 'assetszip') result = readAssets(d.text)
    if (d.cmd === 'lenszip') result = readSnapshot(d.files)
    if (d.cmd === 'diff') result = compare(d.before, d.after)
    if (d.cmd === 'find') result = searchFiles(d.files, d.query)
    if (d.cmd === 'scan') result = analyze(d.input, d.markers)
    if (d.cmd === 'decode') result = await decode(d.mode, d.value)
    if (d.cmd === 'format') {
      if (d.value.length > 600000) throw Error('Форматирование ограничено 600 000 символов.')
      result =
        d.type === 'JSON'
          ? JSON.stringify(JSON.parse(d.value), null, 2)
          : beautify[d.type.toLowerCase()](d.value, { indent_size: 2, wrap_line_length: 96 })
      if (result.length > 3000000) throw Error('Результат форматирования слишком большой.')
    }
    if (d.cmd === 'highlight')
      result = d.lines.map(
        (s) => hljs.highlight(s, { language: d.type.toLowerCase(), ignoreIllegals: true }).value,
      )
    self.postMessage({ result })
  } catch (e) {
    self.postMessage({ error: String(e.message || e).slice(0, 200) })
  }
}
