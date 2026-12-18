import { gameAsset, gameActivity, groupsByHost } from './game.js'
import {
  Radar,
  CodeXml,
  Network,
  Database,
  Braces,
  SlidersHorizontal,
  ChevronRight,
  ChevronLeft,
  Download,
  FileCode2,
  ShieldAlert,
  Info,
  TriangleAlert,
  Search,
  Copy,
  ArrowDownToLine,
  X,
  Settings2,
  FileJson,
  Files,
  FolderTree,
  ScanLine,
  ShieldCheck,
  ArrowRight,
  Plus,
  ChevronDown,
  Radio,
  RefreshCw,
  Check,
} from 'lucide'
import { zipSync, strToU8 } from 'fflate'
import { summary } from './analysis.js'
import { demo } from './demo.js'
import { compareModes, defaults, profiles, simulate } from './environment.js'

const $ = (s) => document.querySelector(s)
const app = $('#app'),
  modal = $('dialog')
const bridge = window.webkit?.messageHandlers?.lens
const esc = (s) =>
  String(s ?? '').replace(
    /[&<>"']/g,
    (x) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[x],
  )
const icon = (symbol, sz = 19) =>
  `<svg width="${sz}" height="${sz}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${symbol
    .map(
      ([tag, o]) =>
        `<${tag} ${Object.entries(o)
          .map(([k, v]) => k + '="' + v + '"')
          .join(' ')}/>`,
    )
    .join('')}</svg>`
const btn = (a, html, style = '', label = '') =>
  `<button type="button" class="${style}" data-a="${esc(a)}" ${label ? 'aria-label="' + esc(label) + '"' : ''}>${html}</button>`
const size = (n) =>
  n == null
    ? '—'
    : n < 1024
      ? n + ' Б'
      : n < 1048576
        ? (n / 1024).toFixed(1) + ' КБ'
        : (n / 1048576).toFixed(1) + ' МБ'
const mono = (s) => `<code>${esc(s)}</code>`
const empty = (s) => `<div class="empty">${esc(s)}</div>`
const hint = (s) => `<p class="hint">${esc(s)}</p>`
const pages = [
  ['overview', 'Обзор', Radar],
  ['code', 'Код', CodeXml],
  ['network', 'Сеть', Network],
  ['store', 'Данные', Database],
  ['env', 'Среда', SlidersHorizontal],
  ['decode', 'Декодер', Braces],
]
const rank = ['Высокий', 'Средний', 'Справка']
const modeNames = {
  html: 'HTML',
  source: 'GET',
  har: 'HAR',
  cache: 'Кэш',
  dom: 'DOM',
  frame: 'Фрейм',
  asset: 'Текст ZIP',
  map: 'Source Map',
  file: 'Файл',
  decoded: 'Декодер',
}
const modes = {
  base64: 'Base64 / Base64URL',
  url: 'URL-кодирование',
  unicode: 'Unicode / JS escapes',
  hex: 'Hex → UTF-8',
  gzip: 'Base64 + Gzip',
  deflate: 'Base64 + Deflate (zlib)',
  json: 'JSON с отступами',
}
const workerURL = URL.createObjectURL(new Blob([__worker__], { type: 'text/javascript' }))
function task(data, timeout = 20000) {
  return new Promise((ok, fail) => {
    const w = new Worker(workerURL)
    const timer = setTimeout(
      () => end({ error: 'Превышено время разбора. Попробуйте меньший файл.' }),
      timeout,
    )
    function end({ result, error }) {
      clearTimeout(timer)
      w.terminate()
      if (error) fail(Error(error))
      else ok(result)
    }
    w.onmessage = (e) => end(e.data)
    w.onerror = () => end({ error: 'Не удалось запустить локальный обработчик.' })
    w.postMessage(data)
  })
}
let report,
  input,
  isDemo,
  page,
  markers = [],
  file = 0,
  display = '',
  formatted = false,
  line = 1,
  part = 0,
  pattern = '',
  hits = [],
  hit = 0,
  codeMode = 'text',
  netMode = 'entries',
  netQuery = '',
  netLimit = 100,
  netOrder = 'time',
  selectedHost = '',
  activity,
  showHosts = false,
  live = false,
  cacheLimit = 100,
  grouped = false,
  selectedFlow = '',
  netFilter = 'all',
  domLimit = 150,
  profile = { ...defaults },
  decoder = { mode: 'base64', value: '', result: '' },
  flash,
  renderID = 0,
  filter = -1
function toast(s) {
  clearTimeout(flash)
  $('#toast').textContent = s
  $('#toast').hidden = false
  flash = setTimeout(() => ($('#toast').hidden = true), 3200)
}
function show(title, contents) {
  modal.innerHTML = `<header><h2>${esc(title)}</h2>${btn('close', icon(X), 'square', 'Закрыть')}</header>${contents}`
  if (!modal.open) modal.showModal()
}
async function scan() {
  report = await task({ cmd: 'scan', input, markers })
  activity = gameActivity(report)
  selectedHost = ''
  showHosts = false
  netOrder = 'time'
  cacheLimit = 100
  selectFile(0)
  netMode = report.entries.length
    ? 'entries'
    : report.packets.length
      ? 'packets'
      : report.calls.length
        ? 'calls'
        : 'references'
  grouped = false
  selectedFlow = ''
  netLimit = 100
  netFilter = 'all'
  netQuery = ''
  filter = -1
}
let keepMarkers = false
function preferences(saved) {
  profile = { ...defaults }
  markers = []
  keepMarkers = false
  try {
    const data = JSON.parse(bridge ? saved || '{}' : localStorage.getItem('Lens.inspector.v2') || '{}')
    for (const [key, fallback] of Object.entries(defaults)) {
      const value = data.profile?.[key]
      if (typeof value !== typeof fallback) continue
      if (key === 'device' && !Object.hasOwn(profiles, value)) continue
      if (typeof value === 'number' && (!Number.isFinite(value) || value < 0 || value > 100000)) continue
      profile[key] = typeof value === 'string' ? value.slice(0, 30) : value
    }
    if (Array.isArray(data.markers)) {
      markers = data.markers
        .filter((s) => typeof s === 'string' && s)
        .slice(0, 10)
        .map((s) => s.slice(0, 80))
      keepMarkers = true
    }
  } catch {}
}
function persist() {
  const body = JSON.stringify({ profile, markers: keepMarkers ? markers : undefined })
  try {
    if (bridge) bridge.postMessage({ action: 'preferences', body })
    else localStorage.setItem('Lens.inspector.v2', body)
  } catch {
    toast('Не удалось сохранить настройки.')
  }
}
window.begin = async (payload, section = 'overview', saved) => {
  try {
    preferences(saved)
    decoder = { mode: 'base64', value: '', result: '' }
    values = []
    input = JSON.parse(payload)
    live = false
    if (input.files?.[0]?.role === 'assetszip')
      input = await task({ cmd: 'assetszip', text: input.files[0].text })
    if (input.files?.some((f) => f.role === 'lenszip'))
      input = await task({ cmd: 'lenszip', files: input.files })
    isDemo = input.kind === 'demo'
    if (isDemo) input = structuredClone(demo)
    await scan()
    if (section === 'compare') {
      go('code')
      if (report.files.length >= 2) {
        comparison()
        await compareSelection()
      }
    } else go(section)
  } catch (e) {
    $('nav').innerHTML = ''
    app.innerHTML = empty(e.message) + (!bridge ? btn('import', 'Выбрать другой файл', 'wide primary') : '')
  }
}
window.updateNetwork = async (payload) => {
  if (input.kind !== 'snapshot' || isDemo || input.archived) return
  const { resources, traffic, journal, notes, frames } = JSON.parse(payload)
  if (input.extended) {
    // Refuse to associate a different frame tree with the HTML held by this snapshot.
    const tree = (list) => JSON.stringify((list || []).map(({ id, parent, url }) => [id, parent, url]))
    if (tree(input.frames) !== tree(frames)) {
      live = false
      if (page === 'network') render()
      return toast('Сменились фреймы. Сделайте новый снимок с фреймами.')
    }
    notes.push('Сеть обновлена отдельно. HTML сохранён на момент снимка.')
  }
  const next = {
    ...input,
    frames:
      frames?.map((row, i) => ({
        ...row,
        html: input.extended ? input.frames[i]?.html : undefined,
        limited: row.limited || (input.extended && input.frames[i]?.limited),
      })) ?? input.frames,
    resources,
    traffic,
    journal,
    notes: [...new Set([...(input.notes || []), ...notes])],
  }
  const result = await task({ cmd: 'scan', input: next, markers })
  input = next
  report = result
  activity = gameActivity(report)
  if (page === 'network') render()
  if (!live) toast('Сеть обновлена')
}
window.appendFile = async (payload) => {
  const data = JSON.parse(payload)
  const target = input.kind === 'snapshot' ? input.cached : input.files
  const amount = target.reduce((s, f) => s + f.text.length, 0) + data.text.length + (input.html?.length || 0)
  if (amount > 12000000 || target.length >= (input.kind === 'snapshot' ? 60 : 80))
    throw Error('Достигнут лимит объёма. Откройте ресурс отдельно.')
  const old = report.files.length
  target.push(data)
  try {
    await scan()
    if (report.files.length <= old) throw Error('Файл не поместился в отчёт.')
    selectFile(report.files.length - 1)
    go('code')
  } catch (e) {
    target.pop()
    await scan()
    go('overview')
    throw e
  }
}
function selectFile(i, l = 1, column = 1) {
  file = i
  display = report.files[i]?.text ?? ''
  formatted = false
  line = l
  part = Math.floor((column - 1) / 1800)
  hits = []
  pattern = ''
  hit = 0
  codeMode = 'text'
}
setInterval(() => {
  if (
    !live ||
    document.hidden ||
    !bridge ||
    page !== 'network' ||
    modal.open ||
    document.activeElement?.tagName === 'INPUT' ||
    input?.archived ||
    isDemo
  )
    return
  bridge.postMessage({ action: 'refreshNetwork' })
}, 5000)
function go(name) {
  if (name !== 'network') live = false
  if (modal.open) modal.close()
  page = name
  $('nav').innerHTML = pages
    .map(([id, title, svg]) => btn('page:' + id, icon(svg, 21) + title, id === page ? 'active' : ''))
    .join('')
  render()
  window.scrollTo(0, 0)
}
function render() {
  renderID++
  const title = pages.find((p) => p[0] === page)[1]
  const refresh =
    page === 'network' && bridge && !isDemo && !input.archived && report.kind === 'snapshot'
      ? btn('refreshNetwork', icon(RefreshCw), 'square', 'Обновить сеть')
      : ''
  app.innerHTML = `<header><div class="shrink"><h1>${title} ${isDemo ? '<em>Демо</em>' : ''}</h1><div class="location">${esc(report.title)}</div></div>
    <div class="actions">${refresh}${btn('markers', icon(Settings2), 'square', 'Мои маркеры')}${btn('export', icon(Download), 'square green', 'Экспорт')}</div></header>
    <main>${{ overview, code, network, store, env, decodeView, decode: decodeView }[page]()}</main>`
  if (page === 'code' && codeMode === 'text' && report.files.length) paintCode()
}
const locationOf = (f) => esc(report.files[f.file].name) + ' · ' + f.line + ':' + f.column
const radar = `<svg class="radar" viewBox="0 0 160 160" aria-hidden="true">
<defs><linearGradient id="wave"><stop stop-color="#55f7bf" stop-opacity="0"/><stop offset="1" stop-color="#55f7bf" stop-opacity=".5"/></linearGradient></defs>
<g fill="none" stroke="currentColor" stroke-opacity=".28">${[17, 34, 51, 68].map((r) => `<circle cx="80" cy="80" r="${r}"/>`).join('')}
<path d="M5 80H155M80 5V155M28 28L132 132M132 28L28 132" stroke-dasharray="2,4"/></g>
<path d="M80 80L64 14A68 68 0 0 1 144 57Z" fill="url(#wave)"/><path d="M80 80L144 57" fill="none" stroke="currentColor"/>
<g fill="currentColor"><circle cx="80" cy="80" r="3"/><circle cx="110" cy="47" r="4"/><circle cx="54" cy="104" r="3"/><circle cx="45" cy="54" r="2"/></g></svg>`
function gamePanel() {
  const g = activity
  if (!g.rows.size && !g.frames.size) return ''
  return (
    '<h2>Загрузка игры</h2><section><article><b>Запросы · ' +
    g.rows.size +
    '　Передано · ' +
    size(g.transferred) +
    '</b>' +
    hint(
      'Сценарии · ' +
        g.scripts +
        '　WASM, пакеты и архивы · ' +
        g.assets +
        '　HTTP 400+ · ' +
        g.errors +
        '　Статус неизвестен · ' +
        g.missing,
    ) +
    hint(
      g.child
        ? 'Из фреймов игры · ' +
            g.child +
            '. Учитываются папки игровых документов и доступные дочерние фреймы.'
        : 'Внутренних запросов фрейма не видно. Запись самого iframe не подтверждает запуск игры.',
    ) +
    [...g.roots]
      .slice(0, 8)
      .map((url) => '<p>' + mono(url + '/') + '</p>')
      .join('') +
    btn('gameNet', 'Смотреть загрузки игры', 'wide primary') +
    '</article></section>'
  )
}
function pager(count) {
  if (count <= 100) return ''
  const start = Math.max(0, netLimit - 100)
  return (
    '<div class="tabs netdisplay">' +
    (start ? btn('netPage:100', 'Первая') + btn('netPage:' + start, '← Назад') : '') +
    (count > netLimit
      ? btn('netPage:' + (netLimit + 100), 'Далее →') +
        btn('netPage:' + Math.ceil(count / 100) * 100, 'Последняя')
      : '') +
    '</div>' +
    hint(start + 1 + '–' + Math.min(count, netLimit) + ' из ' + count)
  )
}
function overview() {
  const stats = rank.map((name, i) => report.findings.filter((f) => f.level === i).length)
  const entries = report.entries.length
  const rows = report.findings
    .map((f, i) =>
      filter >= 0 && filter !== f.level
        ? ''
        : btn(
            'detail:' + i,
            `<span class="icon l${f.level}">${icon([ShieldAlert, TriangleAlert, Info][f.level])}</span>
    <span class="shrink"><b>${esc(f.title)}</b><small>${locationOf(f)}${f.count > 1 ? ' · ×' + f.count : ''}</small></span>${icon(ChevronRight, 17)}`,
            'row',
          ),
    )
    .join('')
  return `<section class="summary">${radar}<div><small>СТАТИЧЕСКИЙ АНАЛИЗ</small>
    <strong>${stats[0] + stats[1]}</strong><b>Сигналы для проверки</b></div></section>
    <div class="stats">${[
      ['code', 'Файлы', report.files.length],
      [
        'network',
        entries ? 'Запросы' : report.packets.length ? 'Пакеты' : 'Ссылки',
        entries || report.packets.length || report.references.length,
      ],
      ['store', 'Базы IDB', report.storage?.databases.length ?? '—'],
    ]
      .map(([to, k, n]) => btn('page:' + to, `<b>${n}</b><small>${k}</small>`))
      .join('')}</div>
    ${input.kind === 'snapshot' && report.coverage.missing.length ? hint('Нет текста для ' + report.coverage.missing.length + ' из ' + report.coverage.scriptPaths + ' путей JS. Откройте «Состав снимка».') : ''}
    ${report.notes.map(hint).join('')}
    ${!bridge ? btn('import', icon(FolderTree) + ' Открыть локальные файлы', 'wide') + hint('Файлы анализируются на устройстве. Страница не отправляет их на сервер.') : ''}
    ${gamePanel()}
    ${toolPanels()}
    <h2>Наблюдения</h2>
    <div class="filters">${['Все', ...rank].map((s, i) => btn('filter:' + (i - 1), s + (i ? ' ' + stats[i - 1] : ''), filter === i - 1 ? 'active' : '')).join('')}</div>
    <section>${rows || empty(report.files.length ? 'В этой группе нет совпадений.' : 'Нет текста для анализа.')}</section>
    ${hint('Совпадения с правилами не доказывают заражение. Отсутствие совпадений не гарантирует безопасность. Проверен только доступный текст.')}`
}
function code() {
  if (!report.files.length)
    return empty('В этом наборе нет доступного кода. Откройте файл или получите исходник.')
  const f = report.files[file]
  return `<div class="tabs">${btn('text', 'Исходники', codeMode === 'text' ? 'active' : '')}${btn('dom', 'Элементы · ' + report.dom.length, codeMode === 'dom' ? 'active' : '')}</div>
  ${
    codeMode === 'dom'
      ? dom()
      : `<label class="picker">${icon(FileCode2)}<select id="files" aria-label="Файлы">${report.files.map((v, i) => `<option value="${i}" ${i === file ? 'selected' : ''}>${esc(v.name)} · ${esc(modeNames[v.role] || v.role)}</option>`).join('')}</select>${icon(ChevronDown, 16)}</label>
  <div class="actions codebar">${btn('hash', f.type + ' · ' + size(f.size) + ' ' + icon(Info, 15))}
    ${['HTML', 'JSON', 'CSS', 'JS'].includes(f.type) ? btn('pretty', formatted ? 'Оригинал' : 'Отступы', formatted ? 'active' : '') : ''}
    ${btn('copycode', icon(Copy, 16), '', 'Копировать код')}${btn('source', icon(Download, 16), '', 'Сохранить текст')}</div>
  <form class="find" id="search">${icon(Search, 16)}<input id="pattern" value="${esc(pattern)}" placeholder="Поиск по коду" maxlength="160" autocomplete="off" autocapitalize="off" spellcheck="false">
  <small>${hits.length ? hit + 1 + '/' + hits.length : ''}</small>${btn('prev', icon(ChevronLeft, 18), '', 'Назад')}${btn('next', icon(ChevronRight, 18), '', 'Далее')}</form>
  ${report.files.length > 1 ? '<div class="tabs extras">' + btn('global', 'Во всех файлах') + btn('compare', 'Сравнить') + '</div>' : ''}
  <div class="numbers" id="source"></div>
  <div class="actions">${btn('up', '← Строки')}${btn('goto', 'К строке')}${btn('down', 'Строки →')}</div>
  ${hint('Оригинал сохраняется как текст UTF-8. Нажмите на строку, чтобы скопировать её или открыть в декодере.')}`
  }`
}
function dom() {
  return `<section class="tree">${
    report.dom
      .slice(0, domLimit)
      .map((n, i) =>
        btn(
          'node:' + i,
          `<span style="padding-left:${n.depth * 10}px">&lt;<b>${esc(n.tag)}</b> ${esc(n.attrs)}&gt;</span>`,
        ),
      )
      .join('') || empty('Для дерева нужен HTML.')
  }</section>
  ${report.dom.length > domLimit ? btn('moreDom', 'Показать ещё', 'wide') : ''}${hint('До 4 000 элементов. Показаны сокращённые атрибуты. Коснитесь тега для перехода к строке.')}`
}
let lines = [],
  current = [],
  first = 0,
  last = 0
function paintCode() {
  const id = renderID
  lines = display.split('\n')
  line = Math.min(lines.length, Math.max(1, line))
  first = Math.max(0, line - 5)
  current = []
  // Bound rendered text even for a single minified line.
  let budget = 42000,
    i = first
  for (; i < lines.length && i < first + 110; i++) {
    const s = lines[i],
      a = i === line - 1 ? Math.min(part, Math.max(0, Math.ceil(s.length / 1800) - 1)) : 0
    current.push({ i: i + 1, s: s.slice(a * 1800, a * 1800 + 1800), a, count: Math.ceil(s.length / 1800) })
    budget -= current.at(-1).s.length
    if (budget <= 0) {
      i++
      break
    }
  }
  last = i
  function write(tokens) {
    $('#source').innerHTML = current
      .map((row, j) => {
        const selected = row.i === line
        let value = tokens?.[j] ?? esc(row.s)
        if (selected && hits[hit]?.[0] === line && hits[hit][1] === row.a) {
          const offset = hits[hit][2],
            end = offset + pattern.length
          value =
            esc(row.s.slice(0, offset)) +
            '<mark>' +
            esc(row.s.slice(offset, end)) +
            '</mark>' +
            esc(row.s.slice(end))
        }
        return `<div class="line ${selected ? 'sel' : ''}"><button data-a="snippet:${j}"><i>${row.i}</i><span>${value || ' '}</span></button>
      ${row.count > 1 ? `<div class="parts">${btn('part:' + j + ':-1', '‹')} Фрагмент ${row.a + 1}/${row.count} ${btn('part:' + j + ':1', '›')}</div>` : ''}</div>`
      })
      .join('')
  }
  write()
  const type = report.files[file].type
  if (['JS', 'CSS', 'HTML', 'JSON'].includes(type))
    task({ cmd: 'highlight', type, lines: current.map((r) => r.s) }, 2500)
      .then((values) => {
        if (id === renderID) write(values)
      })
      .catch(() => {})
}
function search(step) {
  const term = $('#pattern').value
  if (!term) {
    pattern = ''
    hits = []
    render()
    return
  }
  if (pattern !== term || !hits.length) {
    pattern = term
    hits = []
    hit = 0
    for (let i = 0; i < lines.length && hits.length < 1000; i++) {
      let pos = 0
      while (hits.length < 1000 && (pos = lines[i].indexOf(term, pos)) >= 0) {
        hits.push([i + 1, Math.floor(pos / 1800), pos % 1800])
        pos += term.length
      }
    }
  } else hit = (hit + step + hits.length) % hits.length
  if (!hits.length) {
    toast('Совпадений нет')
    return
  }
  ;[line, part] = hits[hit]
  render()
  window.scrollTo(0, 0)
}

const eventNames = {
  add: 'Добавлен элемент',
  remove: 'Удалён элемент',
  change: 'Изменился адрес',
  load: 'Сбой загрузки',
  policy: 'Нарушение CSP',
  media: 'Ошибка мультимедиа',
  graphics: 'Контекст WebGL',
  error: 'Ошибка JavaScript',
  rejection: 'Отклонённый Promise',
}
function toolPanels() {
  const item = (key, ico, title, count) =>
    btn(
      key,
      icon(ico) +
        '<span class="shrink"><b>' +
        title +
        '</b></span><em>' +
        count +
        '</em>' +
        icon(ChevronRight, 16),
      'row',
    )
  const rows = [
    input.kind === 'snapshot'
      ? item(
          'coverage',
          FolderTree,
          'Состав снимка',
          report.coverage.withText + '/' + report.coverage.scriptPaths + ' JS',
        )
      : '',
    report.journal.length ? item('journal', Radio, 'Журнал страницы', report.journal.length) : '',
    report.userscripts.length
      ? item('permissions', ShieldCheck, 'Разрешения UserScript', report.userscripts.length)
      : '',
    report.fragments.length ? item('fragments', Braces, 'Раскрытые строки', report.fragments.length) : '',
    report.conditions.length
      ? item('page:env', SlidersHorizontal, 'Сравнить режимы запуска', report.conditions.length)
      : '',
  ].join('')
  return rows ? '<h2>Инструменты</h2><section>' + rows + '</section>' : ''
}
function permissionsPanel() {
  const contents = report.userscripts
    .map(
      ({ file, rows }) =>
        '<article><b>' +
        esc(report.files[file].name) +
        '</b>' +
        rows
          .map(
            (r) =>
              '<p class="' +
              (r.flag ? 'l1' : '') +
              '">' +
              (r.flag ? '⚠ ' : '') +
              mono('@' + r.key + ' ' + r.value) +
              '</p>',
          )
          .join('') +
        btn('file:' + file, icon(FileCode2) + ' Перейти к коду', 'wide') +
        '</article>',
    )
    .join('')
  show(
    'Права UserScript',
    hint(
      'Отмечены широкие правила адресов, привилегии и внешние зависимости. Файл не выполнялся. До 80 директив на файл.',
    ) + contents,
  )
}
function fragmentsPanel() {
  show(
    'Раскрытые строки',
    hint(
      'Найдены вызовы с буквальными аргументами. Показаны результаты стандартного декодирования без запуска кода.',
    ) +
      report.fragments
        .map(
          (r, j) =>
            '<article><b>' +
            esc(r.method) +
            '</b><small>' +
            esc(report.files[r.file].name) +
            ' · ' +
            r.line +
            '</small><pre>' +
            esc(r.text.slice(0, 800)) +
            (r.text.length > 800 ? '…' : '') +
            '</pre>' +
            btn('fragment:' + j, 'Открыть текст в декодере', 'wide') +
            btn('at:' + r.file + ':' + r.line, 'К исходной строке', 'wide') +
            '</article>',
        )
        .join(''),
  )
}
function journalRows() {
  const q = netQuery.toLowerCase()
  const rows = report.journal.filter((e) =>
    [e.url, e.tag, eventNames[e.kind], e.kind, e.frame ? 'фрейм ' + e.frame : '']
      .join(' ')
      .toLowerCase()
      .includes(q),
  )
  netLimit = Math.min(netLimit, Math.max(100, Math.ceil(rows.length / 100) * 100))
  return (
    pager(rows.length) +
    (rows
      .slice(netLimit - 100, netLimit)
      .map(
        (e) =>
          '<article><div class="between"><b class="' +
          (['error', 'policy', 'load', 'rejection', 'media'].includes(e.kind) ||
          (e.kind === 'graphics' && e.tag !== 'webglcontextrestored')
            ? 'l1'
            : '') +
          '">' +
          esc(eventNames[e.kind] || 'Событие') +
          '</b><small>' +
          e.ms +
          ' мс</small></div><p>' +
          (e.frame ? 'Фрейм ' + e.frame + ' · ' : '') +
          mono(e.tag) +
          (e.disposition === 'report'
            ? ' · только отчёт'
            : e.disposition === 'enforce'
              ? ' · блокировка'
              : '') +
          (e.line ? ' · строка ' + e.line : '') +
          (e.length ? ' · ' + e.length + ' симв.' : '') +
          '</p>' +
          (e.url ? mono(e.url) : '') +
          '</article>',
      )
      .join('') || empty('Событий нет.'))
  )
}
function netTabs() {
  const tabs = [
    ['entries', 'Запросы'],
    ...(report.calls.length || report.kind === 'snapshot' ? [['calls', 'API']] : []),
    ...(report.packets.length ? [['packets', 'Пакеты']] : []),
    ['references', 'Ссылки'],
  ]
  if (report.journal.length) tabs.push(['journal', 'Журнал'])
  return (
    '<div class="tabs">' +
    tabs
      .map(([id, text]) => btn(id, text + ' ' + report[id].length, id === netMode ? 'active' : ''))
      .join('') +
    '</div>'
  )
}
function schema(db) {
  return (
    '<article><b>' +
    esc(db.name) +
    ' · v' +
    (db.version ?? '?') +
    '</b>' +
    (db.schema.length
      ? db.schema
          .map(
            (store) =>
              '<p>' +
              mono(store.name) +
              ' · записей ' +
              (store.count ?? '—') +
              (store.autoIncrement ? ' · автоинкремент' : '') +
              '</p>' +
              (store.indices.length ? '<small>Индексы · ' + esc(store.indices.join(', ')) + '</small>' : ''),
          )
          .join('')
      : '<p>' + esc(db.stores.join(', ') || 'Нет списка хранилищ') + '</p>') +
    '</article>'
  )
}
function modesPanel() {
  if (!report.conditions.length) return ''
  return (
    '<h2>Браузер и экран «Домой»</h2><section>' +
    report.conditions
      .map((r) => {
        const [normal, pwa] = compareModes(r.tree, profile)
        return btn(
          'at:' + r.file + ':' + r.line,
          '<div class="condition">' +
            mono(r.label) +
            '<small>' +
            esc(report.files[r.file].name) +
            ' · ' +
            r.line +
            '</small>' +
            '<div class="between"><span>Вкладка · ' +
            normal +
            '</span><span class="' +
            (pwa !== normal ? 'yes' : '') +
            '">Домой · ' +
            pwa +
            '</span></div></div>',
          'row',
        )
      })
      .join('') +
    '</section>' +
    hint(
      'Сравнение поддерживаемых составных условий с двумя значениями standalone. Полная программа не запускается.',
    )
  )
}
function chooseFiles() {
  const input = document.createElement('input')
  input.type = 'file'
  input.multiple = true
  input.onchange = async () => {
    try {
      const selected = [...input.files]
      if (!selected.length) return
      if (selected.length > 30 || selected.reduce((sum, f) => sum + f.size, 0) > 24000000)
        throw Error('До 30 файлов и 24 МБ суммарно.')
      const files = []
      for (const f of selected) {
        const buffer = await f.arrayBuffer()
        if (/\.(pcapng|pcap|cap|zip)$/i.test(f.name)) {
          const bytes = new Uint8Array(buffer)
          let binary = ''
          for (let i = 0; i < bytes.length; i += 16000)
            binary += String.fromCharCode(...bytes.subarray(i, i + 16000))
          files.push({
            name: f.name,
            text: btoa(binary),
            role: /\.zip$/i.test(f.name) ? 'lenszip' : 'packets',
          })
          continue
        }
        const text = new TextDecoder('utf-8', { fatal: true }).decode(buffer)
        if (text.includes('\0')) throw Error('Поддерживается только текст UTF-8.')
        files.push({ name: f.name, text })
      }
      await window.begin(JSON.stringify({ kind: 'files', files }))
    } catch (e) {
      toast(e.message)
    }
  }
  input.click()
}

const stateNames = new Map([
  ['call', 'Вызов'],
  ['error', 'Ошибка'],
  ['open', 'Открыто'],
  ['closed', 'Закрыто'],
  ['connecting', 'Подключение'],
  ['done', 'Ответ'],
  ['failed', 'Без ответа'],
  ['queued', 'В очереди'],
  ['rejected', 'Отклонено'],
])
const delivery = (r) =>
  [
    r.worker ? 'Service Worker' : '',
    r.delivery === 'cache' ? 'Кэш' : r.delivery,
    r.transfer > 0 && r.kind === 'WebKit' ? 'Есть передача' : '',
  ]
    .filter(Boolean)
    .join(' · ')
const protocol = (r) => [r.scheme?.toUpperCase(), r.protocol].filter(Boolean).join(' · ') || '—'
const endpoint = (address, port) =>
  port == null ? address || '—' : (address.includes(':') ? '[' + address + ']' : address) + ':' + port
function route(r) {
  if (netMode === 'packets') return [endpoint(r.from, r.srcPort), endpoint(r.to, r.dstPort)]
  let src = ''
  try {
    src = new URL(r.from).host
  } catch {}
  return [src || '—', r.host || r.url || '—']
}
const flowKey = (r) => JSON.stringify([...route(r), protocol(r)])
const netFilters = {
  all: ['Все', () => true],
  game: ['Игра', (r) => activity.rows.has(r)],
  children: ['Фреймы', (r) => !!r.frame],
  programs: ['JS и WASM', (r) => ['JS', 'WASM'].includes(gameAsset(r))],
  assets: ['Пакеты игр', (r) => ['WASM', 'Данные игры', 'Архив'].includes(gameAsset(r))],
  large: ['≥ 1 МБ', (r) => Math.max(r.bytes || 0, r.transfer || 0) >= 1048576],
  unknown: ['Нет статуса', (r) => !r.status],
  other: ['Другой источник', (r) => r.cross === true],
  clear: ['HTTP / WS', (r) => ['http', 'ws'].includes(r.scheme)],
  bad: ['Ошибки', (r) => r.status >= 400 || ['error', 'failed', 'rejected'].includes(r.state)],
  sw: ['Service Worker', (r) => r.worker],
  cache: ['Кэш', (r) => r.delivery === 'cache'],
  slow: ['≥ 1 с', (r) => r.duration >= 1000],
  streams: ['Потоки', (r) => ['WebSocket', 'EventSource', 'WebTransport'].includes(r.source)],
}
function network() {
  const update =
    bridge && !isDemo && !input.archived && report.kind === 'snapshot'
      ? btn('live', live ? 'Остановить обновление' : 'Обновлять каждые 5 с', live ? 'wide active' : 'wide')
      : ''

  if (netMode === 'journal')
    return `${netTabs()}
  <div class="find">${icon(Search, 16)}<input id="netq" placeholder="Элемент, путь или событие" value="${esc(netQuery)}" autocapitalize="off"></div>
  ${hint('Время от начала загрузки. До 4 000 событий страницы и ошибок доступных фреймов. Наличие элемента не доказывает запуск кода.')}
  <section id="netlist">${journalRows()}</section>${btn('savejournal', icon(Download) + ' Выгрузить журнал', 'wide')}`
  const info = {
    entries:
      'Запросы страницы, доступных фреймов и данные импорта. Прочерк означает, что сведений нет. Нулевой размер сам по себе не доказывает чтение из кэша.',
    references: 'Ссылки из HTML. Наличие ссылки не подтверждает загрузку.',
    calls:
      'Вызовы главного окна. Сайт может изменить эти данные. Вызов не подтверждает доставку. Включите «Расширения → Потоки» и «Вызовы API» до проверки.',
    packets:
      'Адреса и порты из файла. Для IP показан транспортный протокол или номер. Названия из CSV определены при экспорте.',
  }
  const filters =
    netMode === 'entries'
      ? [
          'all',
          ...(activity.rows.size ? ['game'] : []),
          'children',
          'programs',
          'assets',
          'large',
          'unknown',
          'other',
          'clear',
          'bad',
          'sw',
          'cache',
          'slow',
        ]
      : netMode === 'calls'
        ? ['all', 'streams', 'other', 'clear', 'bad']
        : []
  return `${netTabs()}${update}
    <div class="find">${icon(Search, 16)}<input id="netq" aria-label="Поиск по сети" placeholder="Адрес, порт, протокол или статус" value="${esc(netQuery)}" autocapitalize="off" spellcheck="false">
    <button type="button" aria-label="Очистить" data-a="clearQuery" ${netQuery ? '' : 'hidden'}>${icon(X, 16)}</button></div>
    <div class="filters netfilters">${filters.map((k) => btn('netfilter:' + k, netFilters[k][0], netFilter === k ? 'active' : '')).join('')}</div>
    ${netMode === 'references' ? '' : `<div class="tabs netdisplay">${btn('group:0', 'Список', !grouped ? 'active' : '')}${btn('group:1', 'Направления', grouped ? 'active' : '')}</div>`}
    ${netMode === 'entries' ? '<div class="filters netfilters">' + btn('servers', 'Серверы', showHosts ? 'active' : '') + btn('order:time', 'По времени', !showHosts && netOrder === 'time' ? 'active' : '') + btn('order:new', 'Новое', !showHosts && netOrder === 'new' ? 'active' : '') + btn('order:bytes', 'Крупные', !showHosts && netOrder === 'bytes' ? 'active' : '') + '</div>' : ''}
    <div id="netlist">${netRows()}</div>
    ${hint(info[netMode])}
    ${report.notes
      .filter((n) => /API|пакет|WebKit|HAR/.test(n))
      .map(hint)
      .join('')}
    ${btn('netexport', icon(ArrowDownToLine) + ' Сохранить выборку JSON', 'wide')}`
}
function matching() {
  const q = netQuery.trim().toLowerCase()
  return report[netMode]
    .map((r, i) => ({ r, i }))
    .filter(
      ({ r }) =>
        netFilters[netFilter][1](r) &&
        (!selectedHost || (r.host || '(без хоста)') === selectedHost) &&
        (!selectedFlow || flowKey(r) === selectedFlow) &&
        (!q ||
          [
            r.url,
            gameAsset(r),
            r.type,
            r.status,
            r.source,
            r.script,
            r.method,
            r.from,
            r.to,
            r.srcPort,
            r.dstPort,
            r.family,
            r.capture,
            r.serverIP,
            protocol(r),
            delivery(r),
            stateNames.get(r.state),
          ]
            .join(' ')
            .toLowerCase()
            .includes(q)),
    )
}
function netRows() {
  const rows = matching()
  if (showHosts && netMode === 'entries') {
    const hosts = groupsByHost(rows)
    netLimit = Math.min(netLimit, Math.max(100, Math.ceil(hosts.length / 100) * 100))
    return (
      hint('Хостов · ' + hosts.length + '. Сумма учитывает известные размеры передачи.') +
      '<section>' +
      hosts
        .slice(netLimit - 100, netLimit)
        .map((g) =>
          btn(
            'server:' + g.first,
            '<span class="shrink"><b>' +
              esc(g.host) +
              '</b><small>' +
              g.count +
              ' запросов · ' +
              size(g.bytes) +
              ' · HTTP 400+ · ' +
              g.errors +
              '</small></span>' +
              icon(ChevronRight),
            'row net',
          ),
        )
        .join('') +
      '</section>' +
      pager(hosts.length)
    )
  }
  if (netMode === 'entries') {
    if (netOrder === 'bytes')
      rows.sort((a, b) => (b.r.bytes ?? b.r.transfer ?? -1) - (a.r.bytes ?? a.r.transfer ?? -1))
    else rows.sort((a, b) => (netOrder === 'new' ? -1 : 1) * ((a.r.start ?? 0) - (b.r.start ?? 0)))
  }
  const total = rows.reduce((n, { r }) => Math.max(n, (r.start || 0) + (r.duration || 0)), 1)
  const amount = (r) => (netMode === 'packets' ? r.bytes : r.transfer)
  const sum = rows.reduce((n, { r }) => (amount(r) == null ? n : (n ?? 0) + amount(r)), null)
  let list = rows
  if (grouped) {
    const groups = new Map()
    for (const { r, i } of rows) {
      const key = flowKey(r)
      if (!groups.has(key)) groups.set(key, { r, i, count: 0, bytes: null })
      const g = groups.get(key)
      g.count++
      if (amount(r) != null) g.bytes = (g.bytes || 0) + amount(r)
    }
    list = [...groups.values()].sort((a, b) => b.count - a.count)
  }
  netLimit = Math.min(netLimit, Math.max(100, Math.ceil(list.length / 100) * 100))
  const stat =
    '<div class="between netcount"><small>Записей · ' +
    rows.length +
    (grouped ? ' &nbsp; Направлений · ' + list.length : '') +
    '</small><small>' +
    (sum == null ? '' : 'Известно · ' + size(sum)) +
    '</small></div>'
  return (
    (selectedHost ? btn('servers', icon(ChevronLeft) + ' ' + esc(selectedHost), 'wide') : '') +
    (selectedFlow ? btn('group:1', icon(ChevronLeft) + ' Все направления', 'wide') : '') +
    stat +
    '<section>' +
    (list
      .slice(netLimit - 100, netLimit)
      .map(({ r, i, count, bytes }) => {
        const [from, to] = route(r)
        if (grouped)
          return btn(
            'flow:' + i,
            `<div class="shrink">
        <small>${esc(from)} →</small><b>${esc(to)}</b>
        <div class="between"><small>${esc(protocol(r))} · ×${count}</small><small>${bytes == null ? '' : size(bytes)}</small></div>
        <div class="water"><i style="width:${(100 * count) / rows.length}%"></i></div></div>${icon(ChevronRight, 16)}`,
            'row net',
          )
        if (netMode === 'packets')
          return btn(
            'resource:' + i,
            `<div class="shrink"><div class="between">
        <b class="yes">${esc(r.protocol)}</b><small>#${i + 1} · ${size(r.bytes)}</small></div>
        <small>${esc(from)} →</small><b>${esc(to)}</b></div>`,
            'row net',
          )
        const detail =
          netMode === 'calls'
            ? [
                r.method,
                r.source,
                r.outgoing == null ? '' : '↑ ' + r.outgoing,
                r.incoming == null ? '' : '↓ ' + r.incoming,
              ]
            : [
                r.frame ? 'Фрейм ' + r.frame : '',
                gameAsset(r),
                r.source,
                r.bytes == null ? '' : size(r.bytes),
                delivery(r),
              ]
        const status = r.status || stateNames.get(r.state) || '—'
        return btn(
          'resource:' + i,
          `<div class="shrink">
        <div class="between"><b>${esc(r.url.split('/').pop() || r.url || r.source)}</b><code class="${netFilters.bad[1](r) ? 'l0' : 'l2'}">${esc(status)}</code></div>
        <small>${esc(r.url)}</small>
        <div class="between"><small class="wire">${esc(protocol(r))}${r.cross ? ' · другой источник' : ''}</small>
        <small>${r.duration == null ? '' : r.duration + ' мс'}</small></div>
        <small>${esc(detail.filter(Boolean).join(' · '))}</small>
        ${r.duration == null ? '' : `<div class="water"><i style="margin-left:${((r.start || 0) / total) * 100}%;width:${Math.max(0.5, (r.duration / total) * 100)}%"></i></div>`}</div>`,
          'row net',
        )
      })
      .join('') || empty('Нет доступных записей.')) +
    '</section>' +
    pager(list.length)
  )
}
function store() {
  const s = report.storage
  let left = cacheLimit
  function cacheRows(c, slot) {
    const visible = c.urls.slice(0, Math.max(0, left))
    left -= c.urls.length
    return visible
      .map((url) => {
        const i = report.files.findIndex(
          (f) => f.url === url && f.role === 'cache' && (!f.cacheSlot || f.cacheSlot === slot),
        )
        return i < 0 ? '<p>' + mono(url) + '</p>' : btn('file:' + i, mono(url) + icon(CodeXml, 16), 'wide')
      })
      .join('')
  }
  const files = report.files
    .map((f, i) =>
      f.type === 'JSON'
        ? btn(
            'json:' + i,
            icon(FileJson) +
              `<span class="shrink"><b>${esc(f.name)}</b><small>Поля и значения</small></span>` +
              icon(ChevronRight),
            'row',
          )
        : '',
    )
    .join('')
  return `<h2>IndexedDB</h2><section>${s?.databases.map(schema).join('') || empty('Нет сведений о базах.')}</section>
    ${hint('Для доступных хранилищ показаны индексы и счётчики без чтения записей. Для просмотра данных импортируйте свой JSON из «Файлов».')}
    ${files ? `<h2>Файлы JSON</h2><section>${files}</section>` : ''}
    <h2>Cache Storage</h2><section>${
      s?.caches
        .map(
          (c, i) =>
            '<article><b>' +
            esc(c.name) +
            ' · ' +
            (c.total ?? '?') +
            '</b>' +
            cacheRows(c, i + 1) +
            '</article>',
        )
        .join('') || empty('Нет сведений о кэшах.')
    }</section>
    ${left < 0 ? btn('moreCache', 'Ещё пути кэша', 'wide') : ''}
    <h2>Service Worker</h2><section>${s?.workers.map((w) => `<article>${mono(w.script)}<p>Область · ${esc(w.scope)}</p></article>`).join('') || empty('Нет сведений о регистрациях.')}</section>
    ${s ? s.notes.map(hint).join('') : hint('Для просмотра хранилищ сделайте снимок вкладки.')}`
}
let values = []
function showJSON(i) {
  const root = JSON.parse(report.files[i].text)
  const stack = [['$', root, 0]]
  values = []
  while (stack.length && values.length < 250) {
    const [key, v, depth] = stack.pop()
    if (depth < 20 && v !== null && typeof v === 'object') {
      const keys = Object.keys(v).slice(0, 250).reverse()
      for (const k of keys) stack.push([(key + '.' + k.slice(0, 80)).slice(-240), v[k], depth + 1])
    } else values.push([key, typeof v === 'string' ? v : String(v)])
  }
  show(
    'Поля JSON',
    hint('Первые 250 значений. Нажмите на значение для декодирования.') +
      values
        .map(([k, v], j) =>
          btn(
            'value:' + j,
            `<div class="shrink"><small>${esc(k)}</small><b>${esc(v.slice(0, 90))}</b></div>` +
              icon(ChevronRight),
            'row',
          ),
        )
        .join(''),
  )
}
function env() {
  return `<label class="picker">${icon(SlidersHorizontal)}<select id="device" aria-label="Модель устройства">${Object.keys(
    profiles,
  )
    .map(
      (name) =>
        `<option value="${name}" ${name === profile.device ? 'selected' : ''}>${name} · ${profiles[name].width} px</option>`,
    )
    .join('')}</select>${icon(ChevronDown, 16)}</label>
  ${hint('Профиль платформы · ' + profiles[profile.device].platform + ' · ' + profiles[profile.device].token)}
  <section>${Object.entries({
    standalone: 'Запуск с экрана «Домой»',
    dark: 'Тёмная тема',
    online: 'Сеть доступна',
    motion: 'Движение и ориентация',
    location: 'API геолокации',
  })
    .map(
      ([key, title]) =>
        `<label class="row"><b>${title}</b><input type="checkbox" data-env="${key}" ${profile[key] ? 'checked' : ''}></label>`,
    )
    .join('')}
  ${[
    ['width', 'Ширина, px'],
    ['touch', 'Касания'],
    ['language', 'Язык'],
  ]
    .map(
      ([key, title]) =>
        `<label class="row"><b>${title}</b><input class="short" type="${key === 'language' ? 'text' : 'number'}" data-env="${key}" maxlength="30" value="${esc(profile[key])}"></label>`,
    )
    .join('')}</section>
  ${hint('Локальная модель отдельных проверок. Значения не передаются сайту, датчики не опрашиваются. Код сайта не выполняется.')}
  <div id="comparison">${modesPanel()}</div><div class="between"><h2>Проверки в коде</h2>${btn('reset', 'Сбросить', 'link')}</div><section id="checks">${checks()}</section>`
}
function checks() {
  return (
    simulate(report.files, profile)
      .map((v) =>
        btn(
          'at:' + v.file + ':' + v.line,
          `<span class="shrink">${mono(v.label)}<small>${esc(report.files[v.file].name)} · ${v.line}</small></span><b class="${v.value ? 'yes' : 'no'}">${v.value ? 'true' : 'false'}</b>`,
          'row',
        ),
      )
      .join('') || empty('Знакомые проверки в тексте не найдены.')
  )
}
function decodeView() {
  return `<label class="picker">${icon(Braces)}<select id="mode" aria-label="Способ декодирования">${Object.entries(
    modes,
  )
    .map(([k, v]) => `<option value="${k}" ${k === decoder.mode ? 'selected' : ''}>${v}</option>`)
    .join('')}</select>${icon(ChevronDown, 16)}</label>
  <div class="between"><h2>Исходные данные</h2>${btn('clear', 'Очистить', 'link')}</div>
  <textarea id="encoded" rows="7" placeholder="Вставьте строку" autocapitalize="off" autocorrect="off" spellcheck="false">${esc(decoder.value)}</textarea>
  ${btn('decode', icon(Braces) + ' Декодировать', 'wide primary')}
  <div class="between"><h2>Результат</h2><div class="actions">${btn('copyResult', icon(Copy), '', 'Копировать результат')}${btn('resultFile', icon(Download), '', 'Сохранить результат')}</div></div>
  <textarea readonly rows="6" placeholder="Текст UTF-8">${esc(decoder.result)}</textarea>
  ${decoder.result ? btn('again', 'Использовать как вход', 'wide') + btn('addDecoded', 'Проверить результат', 'wide') : ''}
  ${hint('Декодирование и распаковка не снимают шифрование. Полученный код не запускается.')}`
}
function exportMenu() {
  show(
    'Экспорт',
    hint(
      'В отчёте могут быть внутренние адреса, имена баз и ваши маркеры. Код и DOM могут содержать секреты. Проверьте данные перед передачей.',
    ) +
      btn('report', icon(FileJson) + ' Отчёт без текстов файлов', 'wide') +
      btn('paths', icon(Network) + ' Дамп путей JSON', 'wide') +
      (report.files.length ? btn('zip', icon(Files) + ' Сохранённые файлы и отчёт ZIP', 'wide') : ''),
  )
}
function save(ext, body) {
  if (bridge) bridge.postMessage({ action: 'save', ext, body })
  else {
    const data = ext === 'zip' ? Uint8Array.from(atob(body), (c) => c.charCodeAt(0)) : body
    const a = document.createElement('a')
    a.href = URL.createObjectURL(new Blob([data], { type: 'application/octet-stream' }))
    a.download = 'Lens.' + ext
    a.click()
    setTimeout(() => URL.revokeObjectURL(a.href), 3000)
  }
  modal.close()
}
function saveZIP() {
  const content = { 'report.json': strToU8(JSON.stringify(summary(report))) }
  report.files.forEach((f, i) => {
    content['sources/' + (i + 1) + '-' + f.name.replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 90) + '.txt'] =
      strToU8(f.text)
  })
  const bytes = zipSync(content, { level: 1 })
  let s = ''
  for (let i = 0; i < bytes.length; i += 16000) s += String.fromCharCode(...bytes.subarray(i, i + 16000))
  save('zip', btoa(s))
}
async function copy(body) {
  if (bridge) bridge.postMessage({ action: 'copy', body })
  else await navigator.clipboard.writeText(body)
  toast('Скопировано')
}
function toDecoder(value) {
  decoder.value = value
  decoder.result = ''
  go('decode')
}
function showResource(i) {
  const r = report[netMode][i]
  const packet = netMode === 'packets'
  const fields = (data) =>
    '<section><article>' +
    Object.entries(data)
      .filter(([, value]) => value !== undefined)
      .map(([k, v]) => `<p class="between metric">${k} <b>${esc(v || v === 0 ? v : '—')}</b></p>`)
      .join('') +
    '</article></section>'
  const [from, to] = packet ? route(r) : [r.from || '—', r.url || '—']
  let content = `<article class="direction"><small>Откуда</small>${mono(from)}
    <small>Куда</small>${mono(to)}${r.script ? '<small>Скрипт</small>' + mono(r.script) : ''}</article>`
  if (packet) {
    content += fields({
      Файл: r.capture,
      Протокол: r.protocol,
      Сеть: r.family,
      'Время, мс': r.start,
      'Длина, Б': r.bytes,
      'Записано, Б': r.captured,
    })
    if (r.truncated) content += hint('Заголовок обрезан или повреждён.')
    return show(
      'Пакет № ' + (i + 1),
      content + btn('copyurl:' + i, icon(Copy) + ' Копировать адреса', 'wide'),
    )
  }
  content += fields({
    Наблюдение: r.kind,
    Фрейм: r.frame || undefined,
    Схема: r.scheme?.toUpperCase(),
    Протокол: r.protocol,
    'Инициатор или метод': r.source,
    Метод: r.method,
    HTTP: r.status,
    'IP сервера': r.serverIP || undefined,
    Состояние: stateNames.get(r.state),
    'Сообщений ↑': r.outgoing ?? undefined,
    'Сообщений ↓': r.incoming ?? undefined,
    'Код закрытия': r.closeCode ?? undefined,
    Доставка: r.kind === 'WebKit' || r.kind === 'HAR' ? delivery(r) : undefined,
    Перенаправлений: r.redirects ?? undefined,
    Размер: size(r.bytes),
    'До распаковки': size(r.encoded),
    Передано: size(r.transfer),
  })
  if (r.kind !== 'Ссылка')
    content +=
      '<h2>Время · мс</h2>' +
      fields({
        Начало: r.start,
        DNS: r.dns,
        Соединение: r.connect,
        'В том числе TLS': r.tls,
        'До первого байта': r.wait,
        Получение: r.receive,
        Всего: r.duration,
      })
  if (r.source === 'navigation')
    content += hint('Для навигации «Откуда» — адрес из document.referrer, если он доступен.')
  if (r.worker) content += hint('Участвовал Service Worker. Он мог обратиться к сети или кэшу.')
  if (r.file != null) content += btn('file:' + r.file, 'Код ответа', 'wide primary')
  if (r.url && r.file == null) {
    const matches = report.files
      .map((file, i) => ({ file, i }))
      .filter((x) => x.file.url === r.url && ['cache', 'har', 'frame', 'source', 'dom'].includes(x.file.role))
    for (const { file, i } of matches)
      content += btn(
        'file:' + i,
        'Открыть · ' + esc(modeNames[file.role] || 'Текст') + ' · ' + esc(file.name),
        'wide',
      )
    if (matches.length)
      content += hint('Совпал путь без параметров. Версия сохранённого текста может отличаться.')
    else if (['WASM', 'JS', 'Данные игры', 'Архив'].includes(gameAsset(r)))
      content += hint('Есть данные о загрузке. Содержимого в снимке нет.')
  }
  if (r.url) content += btn('copyurl:' + i, icon(Copy) + ' Копировать путь', 'wide')
  if (bridge && !isDemo && !input.archived && /^https:\/\//.test(r.url) && r.kind !== 'API')
    content += btn('request:' + i, icon(Radio) + ' Получить текст отдельным GET', 'wide')
  show(r.kind === 'API' ? 'Вызов API' : 'Ресурс', content)
}
function detail(i) {
  const f = report.findings[i]
  const s = report.files[f.file].text.slice(Math.max(f.offset - 50, 0), f.offset + 180)
  show(
    f.title,
    `<strong class="l${f.level}">${rank[f.level]}</strong><p>${locationOf(f)}</p><p>${esc(f.help)}</p><pre>${esc(s)}</pre>` +
      btn(
        'at:' + f.file + ':' + f.line + ':' + f.column,
        'К строке ' + f.line + icon(ArrowRight),
        'wide primary',
      ),
  )
}

function comparison() {
  function picker(name, label, n) {
    return (
      '<label class="picker">' +
      label +
      '<select id="' +
      name +
      '">' +
      report.files
        .map(
          (f, i) =>
            '<option value="' + i + '" ' + (n === i ? 'selected' : '') + '>' + esc(f.name) + '</option>',
        )
        .join('') +
      '</select></label>'
    )
  }
  show(
    'Сравнение строк',
    picker('before', 'До', file) +
      picker('after', 'После', file === 0 ? 1 : 0) +
      btn('runCompare', 'Сравнить', 'primary wide') +
      '<div id="differences"></div>',
  )
}
async function compareSelection() {
  const output = $('#differences'),
    a = Number($('#before').value),
    b = Number($('#after').value)
  if (a === b) {
    output.innerHTML = hint('Выберите два разных файла.')
    return
  }
  output.innerHTML = hint('Сравниваем файлы…')
  try {
    const { added, removed, rows } = await task({
      cmd: 'diff',
      before: report.files[a].text,
      after: report.files[b].text,
    })
    output.innerHTML = rows.length
      ? hint(
          'Добавлено ' +
            added +
            ' · Удалено ' +
            removed +
            '. Нажмите для перехода к строке.' +
            (added + removed > rows.length ? ' Показаны первые 160 строк.' : ''),
        ) +
        rows
          .map((r) =>
            btn(
              'at:' + (r.side ? b : a) + ':' + r.line + ':' + r.column,
              '<b>' + (r.side ? '+' : '−') + ' ' + r.line + '</b> ' + mono(r.sample || '↵'),
              'result ' + (r.side ? 'added' : 'removed'),
            ),
          )
          .join('')
      : empty('Файлы совпадают.')
  } catch (e) {
    output.innerHTML = hint(e.message)
  }
}
async function searchAll() {
  const query = $('#query').value,
    output = $('#results')
  if (!query) return
  output.innerHTML = hint('Идёт поиск…')
  const rows = await task({ cmd: 'find', files: report.files.map((f) => f.text), query })
  if ($('#query')?.value !== query) return
  output.innerHTML = rows.length
    ? hint('Совпадений ' + rows.length + (rows.length === 100 ? ' или больше' : '')) +
      rows
        .map((r) =>
          btn(
            'match:' + r.file + ':' + r.line + ':' + r.column,
            '<b>' +
              esc(report.files[r.file].name) +
              ' · ' +
              r.line +
              ':' +
              r.column +
              '</b><br>' +
              mono(r.sample),
            'result',
          ),
        )
        .join('')
    : empty('Совпадений нет.')
  output.querySelectorAll('button').forEach((button) => (button.dataset.query = query))
}
async function action(key, button) {
  const [a, k, j, c] = key.split(':'),
    i = Number(k),
    f = report.files[file]
  switch (a) {
    case 'compare':
      comparison()
      break
    case 'runCompare':
      await compareSelection()
      break
    case 'global':
      show(
        'Поиск по исходникам',
        '<form class="find" id="globalSearch"><input id="query" autocapitalize="off" autocomplete="off" spellcheck="false" maxlength="160" placeholder="Точный текст"><button>Найти</button></form><div id="results"></div>',
      )
      $('#query').value = $('#pattern').value
      $('#query').focus()
      if ($('#query').value) await searchAll()
      break
    case 'match':
      selectFile(i, Number(j), Number(c))
      pattern = button.dataset.query
      hits = [[line, part, (Number(c) - 1) % 1800]]
      go('code')
      break
    case 'import':
      chooseFiles()
      break
    case 'saveCoverage':
      save('json', JSON.stringify({ coverage: report.coverage, frames: report.frames }, null, 2))
      break
    case 'coverage':
      coverageView()
      break
    case 'permissions':
      permissionsPanel()
      break
    case 'fragments':
      fragmentsPanel()
      break
    case 'fragment':
      toDecoder(report.fragments[i].text)
      break
    case 'journal':
      selectedHost = ''
      netLimit = 100
      showHosts = false
      netMode = 'journal'
      netQuery = ''
      go('network')
      break
    case 'savejournal':
      save('json', JSON.stringify(report.journal, null, 2))
      break
    case 'page':
      go(k)
      break
    case 'close':
      modal.close()
      break
    case 'export':
      exportMenu()
      break
    case 'paths':
      save(
        'json',
        JSON.stringify(
          {
            entries: report.entries,
            calls: report.calls,
            packets: report.packets,
            references: report.references,
            cache: report.storage?.caches,
          },
          null,
          2,
        ),
      )
      break
    case 'report':
      save('json', JSON.stringify(summary(report)))
      break
    case 'zip':
      saveZIP()
      break
    case 'filter':
      filter = i
      render()
      break
    case 'detail':
      detail(i)
      break
    case 'file':
    case 'at':
      selectFile(i, Number(j) || 1, Number(c) || 1)
      go('code')
      break
    case 'node': {
      const n = report.dom[i]
      selectFile(n.file, n.line)
      go('code')
      break
    }
    case 'text':
    case 'dom':
      codeMode = a
      render()
      break
    case 'moreDom':
      domLimit += 150
      render()
      break
    case 'resource':
      showResource(i)
      break
    case 'copyurl':
      await copy(netMode === 'packets' ? route(report.packets[i]).join(' → ') : report[netMode][i].url)
      break
    case 'request':
      modal.close()
      bridge.postMessage({ action: 'request', url: report[netMode][i].url })
      break
    case 'live':
      live = !live
      if (live) {
        netOrder = 'new'
        netLimit = 100
      }
      render()
      break
    case 'refreshNetwork':
      bridge.postMessage({ action: 'refreshNetwork' })
      break
    case 'netexport':
      save('json', JSON.stringify({ [netMode]: matching().map(({ r }) => r) }, null, 2))
      break
    case 'group':
    case 'flow':
    case 'netfilter':
    case 'clearQuery':
      if (a === 'group') {
        showHosts = false
        grouped = i === 1
        selectedFlow = ''
      }
      if (a === 'flow') {
        grouped = false
        selectedFlow = flowKey(report[netMode][i])
      }
      if (a === 'netfilter') {
        netFilter = k
        selectedFlow = ''
      }
      if (a === 'clearQuery') netQuery = ''
      netLimit = 100
      render()
      window.scrollTo(0, 0)
      break
    case 'calls':
    case 'packets':
    case 'entries':
    case 'references':
      netQuery = selectedFlow = ''
      grouped = false
      netFilter = 'all'
      selectedHost = ''
      showHosts = false
      netMode = a
      netLimit = 100
      render()
      break
    case 'netPage':
      netLimit = i
      $('#netlist').innerHTML = netMode === 'journal' ? journalRows() : netRows()
      $('#netlist').scrollIntoView()
      break
    case 'servers':
    case 'server':
    case 'order':
      showHosts = a === 'servers' ? !showHosts || !!selectedHost : false
      if (a === 'server') selectedHost = report.entries[i].host || '(без хоста)'
      if (a === 'servers') selectedHost = ''
      selectedFlow = ''
      grouped = false
      if (a === 'order') netOrder = k
      netLimit = 100
      render()
      break
    case 'gameNet':
      netMode = 'entries'
      netFilter = 'game'
      netQuery = selectedFlow = selectedHost = ''
      grouped = showHosts = false
      netLimit = 100
      go('network')
      break
    case 'moreCache':
      cacheLimit += 100
      render()
      break
    case 'hash':
      show(
        'Файл',
        `<p>${esc(f.name)}</p><p>${mono(f.url)}</p><h2>SHA-256 · текст UTF-8</h2><p>${mono(f.hash)}</p>` +
          btn('copyHash', icon(Copy) + ' Копировать хеш', 'wide'),
      )
      break
    case 'copyHash':
      await copy(f.hash)
      break
    case 'copycode':
      await copy(display)
      break
    case 'source':
      save('txt', f.text)
      break
    case 'pretty': {
      const id = renderID
      const value = formatted ? f.text : await task({ cmd: 'format', value: f.text, type: f.type })
      if (id !== renderID) return
      display = value
      formatted = !formatted
      line = 1
      part = 0
      pattern = ''
      hits = []
      render()
      break
    }
    case 'next':
    case 'prev':
      search(a === 'next' ? 1 : -1)
      break
    case 'up':
    case 'down':
      line = a === 'up' ? Math.max(1, first - 15) : Math.min(lines.length, last + 1)
      part = 0
      render()
      window.scrollTo(0, 0)
      break
    case 'part':
      line = current[i].i
      part = Math.max(0, Math.min(current[i].count - 1, current[i].a + Number(j)))
      render()
      break
    case 'goto':
      show(
        'Перейти к строке',
        `<input id="line" class="wide" type="number" min="1" max="${lines.length}" placeholder="1 – ${lines.length}">` +
          btn('jump', 'Перейти', 'wide primary'),
      )
      break
    case 'jump':
      line = Math.trunc(Number($('#line').value)) || 1
      part = 0
      go('code')
      break
    case 'snippet':
      show(
        'Строка ' + current[i].i,
        `<pre>${esc(current[i].s)}</pre>` +
          btn('copyLine:' + i, 'Копировать строку', 'wide') +
          btn('lineDecode:' + i, 'Открыть в декодере', 'wide'),
      )
      break
    case 'copyLine':
      await copy(lines[current[i].i - 1])
      break
    case 'lineDecode':
      toDecoder(lines[current[i].i - 1])
      break
    case 'reset':
      profile = { ...defaults }
      persist()
      render()
      break
    case 'json':
      showJSON(i)
      break
    case 'value':
      toDecoder(values[i][1])
      break
    case 'markers':
      show(
        'Мои маркеры',
        hint('До 10 буквальных строк по 80 символов. По одной на строку.') +
          `<textarea id="markers" spellcheck="false" rows="7" autocapitalize="off">${esc(markers.join('\n'))}</textarea>` +
          '<label class="row">Запомнить на устройстве<input id="keep" type="checkbox" ' +
          (keepMarkers ? 'checked' : '') +
          '></label>' +
          btn('apply', 'Проверить заново', 'wide primary'),
      )
      break
    case 'apply':
      markers = $('#markers')
        .value.split('\n')
        .map((s) => s.trim().slice(0, 80))
        .filter(Boolean)
        .slice(0, 10)
      keepMarkers = $('#keep').checked
      persist()
      await scan()
      go('overview')
      break
    case 'clear':
      decoder.value = ''
      decoder.result = ''
      render()
      break
    case 'decode': {
      if (!decoder.value) throw Error('Введите данные.')
      const id = renderID,
        value = decoder.value
      const result = await task({ cmd: 'decode', mode: decoder.mode, value: decoder.value })
      if (id === renderID && value === decoder.value) {
        decoder.result = result
        render()
      }
      break
    }
    case 'copyResult':
      await copy(decoder.result)
      break
    case 'resultFile':
      save('txt', decoder.result)
      break
    case 'again':
      toDecoder(decoder.result)
      break
    case 'addDecoded':
      await window.appendFile(JSON.stringify({ name: 'decoded.txt', text: decoder.result, role: 'decoded' }))
      break
  }
}
document.addEventListener('click', (e) => {
  const button = e.target.closest('button[data-a]')
  if (button)
    action(button.dataset.a, button).catch((err) => {
      if (modal.open) modal.close()
      toast('Ошибка. ' + String(err.message).slice(0, 120))
    })
})
document.addEventListener('submit', (e) => {
  e.preventDefault()
  if (e.target.id === 'search') search(1)
  if (e.target.id === 'globalSearch')
    searchAll().catch((e) => {
      if ($('#results')) $('#results').innerHTML = hint(e.message)
    })
})
document.addEventListener('input', (e) => {
  const el = e.target
  if (el.id === 'netq') {
    netQuery = el.value
    const clear = document.querySelector('[data-a="clearQuery"]')
    if (clear) clear.hidden = !netQuery
    netLimit = 100
    $('#netlist').innerHTML = netMode === 'journal' ? journalRows() : netRows()
  }
  if (el.id === 'encoded') {
    decoder.value = el.value
    decoder.result = ''
    $('textarea[readonly]').value = ''
    for (const button of document.querySelectorAll('[data-a=again],[data-a=addDecoded]')) button.hidden = true
  }
})
document.addEventListener('change', (e) => {
  const el = e.target
  if (el.id === 'files') {
    selectFile(Number(el.value))
    render()
  }
  if (el.id === 'mode') {
    decoder.mode = el.value
    decoder.result = ''
    render()
  }
  if (el.id === 'device') {
    const { width, touch } = profiles[el.value]
    Object.assign(profile, { device: el.value, width, touch })
    persist()
    render()
  }
  if (el.dataset.env) {
    profile[el.dataset.env] =
      el.type === 'checkbox' ? el.checked : el.type === 'number' ? Number(el.value) : el.value
    persist()
    $('#checks').innerHTML = checks()
    $('#comparison').innerHTML = modesPanel()
  }
})
if (!bridge) window.begin('{"kind":"demo"}')

function coverageView() {
  const c = report.coverage
  const frames = report.frames
    .map((f) => {
      let text =
        '<h2>Фрейм ' +
        f.id +
        (f.parent ? ' · внутри № ' + f.parent : '') +
        '</h2>' +
        mono(f.url || 'Адрес неизвестен')
      if (f.state === 'unavailable')
        text += hint('Документ недоступен. Возможны другой источник, пустой документ или ограничение WebKit.')
      else {
        text += hint(
          'Документ · ' + f.state + ' · Canvas ' + (f.canvas ?? '—') + ' · Скрипты ' + (f.scripts ?? '—'),
        )
        text += hint(
          'Запросы ' +
            (f.entries ?? '—') +
            ' из ' +
            (f.observed ?? '—') +
            ' · Ошибки журнала ' +
            (f.journal ? f.errors : 'нет данных'),
        )
        text += hint(
          'crossOriginIsolated · ' + String(f.isolated) + ' · Защищённый контекст · ' + String(f.secure),
        )
      }
      if (f.allow.length)
        text += hint('Атрибут allow · ' + f.allow.join(', ') + '. Перечень не подтверждает выдачу доступа.')
      if (f.limited) text += hint('Снята только часть данных.')
      if (Number.isInteger(f.file)) text += btn('file:' + f.file, 'Открыть HTML фрейма', 'wide')
      return '<article>' + text + '</article>'
    })
    .join('')
  show(
    'Состав снимка',
    '<section><article><b>Доступны тексты JS · ' +
      c.withText +
      ' из ' +
      c.scriptPaths +
      '</b>' +
      hint('Уникальные пути без параметров. Совпадение пути не подтверждает версию или исполнение скрипта.') +
      hint(
        'Без статуса HTTP · ' +
          c.unknownStatus +
          ' из ' +
          report.entries.length +
          '. События CSS и CSP · ' +
          c.stylesheetViolations +
          '. Ошибки ресурсов · ' +
          c.resourceErrors +
          '.',
      ) +
      hint(
        'Сохранено документов фреймов · ' +
          c.frameDocuments +
          '. Ссылок iframe в HTML · ' +
          c.frameTags +
          '.',
      ) +
      (!report.extended
        ? hint('Для HTML доступных вложенных страниц выберите «Ещё → Снимок с фреймами» на открытой вкладке.')
        : '') +
      '</article>' +
      frames +
      '</section>' +
      (c.missing.length
        ? '<h2>Нет текста · ' +
          c.missing.length +
          '</h2>' +
          hint('Показаны первые 80 путей. Анализ не запрашивает их повторно.') +
          c.missing
            .slice(0, 80)
            .map((s) => '<p>' + mono(s) + '</p>')
            .join('')
        : '') +
      btn('saveCoverage', 'Сохранить сводку JSON', 'wide'),
  )
}
