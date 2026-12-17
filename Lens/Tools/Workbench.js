// Runs in Lens.Inspection, in the main document only. No message handlers or network calls.
;(() => {
  if (globalThis.__lensWorkbench) return
  const host = document.createElement('div')
  host.setAttribute('data-lens-ui', 'editor')
  host.style.cssText =
    'all:initial!important;position:fixed!important;inset:0!important;z-index:2147483647!important;pointer-events:none!important;display:block!important;visibility:visible!important'
  const root = host.attachShadow({ mode: 'closed' })
  const styles = document.createElement('style')
  styles.textContent = [
    '*{box-sizing:border-box;font:inherit;color:inherit;-webkit-tap-highlight-color:transparent}',
    ':host{color-scheme:dark}',
    '.box,.pick,.frame{position:fixed;left:0;right:0;font:500 14px/1.45 -apple-system,system-ui,sans-serif;color:#f1f5f8;direction:ltr;text-align:left}',
    '.box{padding:10px 12px max(12px,env(safe-area-inset-bottom));bottom:0;background:#101721;border-radius:20px 20px 0 0;border:1px solid #2d3948;box-shadow:0 0 24px #02081042;pointer-events:auto;max-height:53dvh;overflow:auto;overscroll-behavior:contain;margin:auto;max-width:680px}',
    '.box.top{top:0;bottom:auto;border-radius:0 0 20px 20px}',
    '.row{display:flex;align-items:center;gap:6px;min-width:0}.spread{justify-content:space-between}.scroll{overflow:auto;scrollbar-width:none;flex:none}',
    '.grow{flex:1;min-width:0}.cut{text-overflow:ellipsis;overflow:hidden;white-space:nowrap}',
    '.frame{outline:2px solid #19ca9b;outline-offset:-1px;pointer-events:none;background:#34e0b833;right:auto}',
    '.pick{inset:0;pointer-events:auto;background:transparent;touch-action:pan-y;cursor:crosshair}',
    '.tip{position:absolute;left:12px;right:12px;bottom:max(14px,env(safe-area-inset-bottom));padding:10px 14px;background:#101721;color:#fff;border-radius:16px;box-shadow:0 3px 25px #0004}',
    '.chip{color:#66eac6;font-weight:650;font-size:12px}.sub{color:#acbdcd;font-size:12px;overflow-wrap:anywhere;white-space:normal}.warn{color:#ffcb78;font-size:12px;margin:6px 0}',
    'button{background:#202d3b;display:inline-flex;align-items:center;justify-content:center;flex:none;border:none;padding:6px 11px;min-height:37px;border-radius:10px;font-weight:600;white-space:nowrap;cursor:pointer;font-size:13px}',
    'button.primary{color:#07271e;background:#64edbf}button.danger{color:#ff9b9b}button:disabled{opacity:.38}button:active{opacity:.6}',
    '.actions{display:flex;gap:6px;flex-wrap:wrap;margin-top:8px}.tabs{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:4px;padding:8px 0}.tabs button{background:#151f2c;color:#b1c2d6;padding:6px 3px;min-height:36px}@media(min-width:510px){.tabs{grid-template-columns:repeat(6,minmax(0,1fr))}}.tabs .chosen{background:#163d34;color:#75efcf}',
    'pre,code{font:12px/1.45 ui-monospace,Menlo,monospace;white-space:pre-wrap;overflow-wrap:anywhere;user-select:text;-webkit-user-select:text}',
    'pre,textarea,input,select{margin:4px 0;color:#e3effb;background:#0a1018;border:1px solid #2a3849;padding:9px;border-radius:10px;display:block;width:100%;min-width:0}',
    'input,textarea,select{font-size:16px}textarea{resize:vertical;min-height:78px}pre{max-height:19dvh;overflow:auto}',
    '.item{margin:4px 0;width:100%;justify-content:start;overflow:hidden;text-overflow:ellipsis;display:block;text-align:left}',
    '.label{padding:6px 0 0;font-weight:650;font-size:13px}.space{margin-top:8px}.head{padding-bottom:8px;border-bottom:1px solid #293747}',
    '.props{display:grid;grid-template-columns:42% 1fr;gap:4px 8px;padding:8px 0}.props code{min-width:0}.props code:nth-child(odd){color:#94b1de}',
    '@media(max-height:500px){.box{max-height:67dvh}}',
  ].join('\n')
  try {
    const sheet = new CSSStyleSheet()
    sheet.replaceSync(styles.textContent)
    root.adoptedStyleSheets = [sheet]
  } catch {
    root.append(styles)
  }
  function node(tag, cls = '', text = '') {
    const el = document.createElement(tag)
    el.className = cls
    el.textContent = text
    return el
  }
  const box = node('div', 'box'),
    frame = node('div', 'frame'),
    curtain = node('div', 'pick')
  root.append(frame, box, curtain)
  let current = null,
    mode = 'html',
    active = false,
    notice = '',
    dock = 'bottom',
    history = [],
    future = []
  let search = '',
    updateHandle = 0
  function group(cls, ...children) {
    const el = node('div', cls)
    el.append(...children)
    return el
  }
  function button(label, fn, cls = '', disabled = false) {
    const b = node('button', cls, label)
    b.type = 'button'
    b.disabled = disabled
    b.addEventListener('click', (e) => {
      e.stopPropagation()
      try {
        fn()
      } catch (err) {
        message(err.message)
      }
    })
    return b
  }
  function input(value = '', placeholder = '', tag = 'input') {
    const el = node(tag)
    el.value = value
    el.placeholder = placeholder
    el.autocapitalize = 'off'
    el.spellcheck = false
    el.autocomplete = 'off'
    return el
  }
  function name(el) {
    if (!el) return ''
    return (
      el.localName +
      (el.id ? '#' + el.id : '') +
      Array.from(el.classList)
        .slice(0, 3)
        .map((c) => '.' + c)
        .join('')
    ).slice(0, 160)
  }
  function ours(el) {
    return !!el?.closest?.('[data-lens-ui]')
  }
  function editable(el) {
    return (
      el &&
      el.isConnected &&
      !ours(el) &&
      !/^(HTML|HEAD|BODY|SCRIPT|STYLE|NOSCRIPT|TEMPLATE|META|LINK|TITLE|BASE)$/i.test(el.tagName) &&
      !el.closest('head')
    )
  }
  function path(el) {
    let parts = []
    for (let n = el; n && parts.length < 24; n = n.parentElement) {
      if (n.id && document.querySelectorAll('#' + CSS.escape(n.id)).length === 1) {
        parts.unshift('#' + CSS.escape(n.id))
        break
      }
      const parent = n.parentElement
      const pos = parent ? Array.prototype.indexOf.call(parent.children, n) + 1 : 0
      parts.unshift(CSS.escape(n.localName) + (pos ? ':nth-child(' + pos + ')' : ''))
    }
    return parts.join(' > ')
  }
  function message(text) {
    notice = text
    const warn = box.querySelector('.warn')
    if (warn) {
      warn.textContent = text
      warn.style.display = 'block'
      warn.scrollIntoView({ block: 'nearest' })
    }
  }
  function position() {
    updateHandle = 0
    if (!active || !current?.isConnected || curtain.style.display !== 'none') {
      frame.style.display = 'none'
      return
    }
    const r = current.getBoundingClientRect()
    Object.assign(frame.style, {
      display: r.width && r.height ? 'block' : 'none',
      left: r.left + 'px',
      top: r.top + 'px',
      width: r.width + 'px',
      height: r.height + 'px',
    })
  }
  const refresh = () => {
    if (!updateHandle) updateHandle = requestAnimationFrame(position)
  }
  const observer = typeof ResizeObserver === 'function' ? new ResizeObserver(refresh) : null
  function show() {
    if (!host.isConnected) document.documentElement.append(host)
    active = true
    addEventListener('scroll', refresh, true)
    addEventListener('resize', refresh)
  }
  function close() {
    active = false
    observer?.disconnect()
    host.remove()
    removeEventListener('scroll', refresh, true)
    removeEventListener('resize', refresh)
  }
  function pick() {
    show()
    box.style.display = 'none'
    frame.style.display = 'none'
    curtain.style.display = 'block'
    const tip = group(
      'tip row spread',
      node('div', 'grow', 'Коснитесь элемента на странице'),
      button('Отмена', () => (current?.isConnected ? select(current) : close())),
    )
    curtain.replaceChildren(tip)
  }
  curtain.addEventListener('click', (event) => {
    event.preventDefault()
    event.stopPropagation()
    if (event.target !== curtain) return
    curtain.style.display = 'none'
    const target = document.elementFromPoint(event.clientX, event.clientY)
    if (!target || ours(target)) return pick()
    select(target, 'html', true)
  })
  function select(el, next = mode, auto = false) {
    if (!el?.isConnected || ours(el)) return message('Элемент больше не доступен. Выберите другой.')
    show()
    current = el
    mode = next
    notice = ''
    if (auto) dock = el.getBoundingClientRect().top > innerHeight * 0.47 ? 'top' : 'bottom'
    observer?.disconnect()
    observer?.observe(el)
    curtain.style.display = 'none'
    box.style.display = 'block'
    render()
  }
  function remember(change) {
    change.apply()
    history.push(change)
    if (history.length > 30) history.shift()
    future = []
    select(change.after?.isConnected ? change.after : change.el)
  }
  function travel(back) {
    const from = back ? history : future,
      to = back ? future : history
    const step = from.at(-1)
    if (!step) return
    try {
      if (back) step.revert()
      else step.apply()
      from.pop()
      to.push(step)
      const focus = back ? step.el : step.after || step.el
      select(focus?.isConnected ? focus : document.body, 'html')
    } catch {
      from.pop()
      message('Страница уже изменила узел. Операция пропущена.')
    }
  }
  function assert(test) {
    if (!test) throw Error('Элемент изменился. Выберите его заново.')
  }
  function attr(key, value) {
    const el = current
    if (
      !editable(el) ||
      !['id', 'title', 'alt', 'class', 'aria-label', 'role', 'lang', 'dir', 'hidden', 'style'].includes(key)
    )
      return
    const before = el.getAttribute(key)
    const set = (val, expected) => {
      assert(el.isConnected && el.getAttribute(key) === expected)
      if (val === null) el.removeAttribute(key)
      else el.setAttribute(key, val)
    }
    if (before !== value) remember({ el, apply: () => set(value, before), revert: () => set(before, value) })
    else message('Изменений нет.')
  }
  function css(key, value) {
    const el = current,
      style = el.ownerDocument.createElement('div').style
    style.cssText = el.getAttribute('style') || ''
    if (value) {
      if (value.length > 140 || /[;{}\\@!]|url\s*\(|var\s*\(/i.test(value) || !CSS.supports(key, value))
        return message('Введите корректное значение CSS без ссылок и !important.')
      style.setProperty(key, value, 'important')
    } else style.removeProperty(key)
    attr('style', style.cssText || null)
  }
  function remove() {
    const el = current,
      parent = el.parentElement,
      next = el.nextSibling
    if (!editable(el) || !parent) return
    remember({
      el,
      after: parent,
      apply: () => {
        assert(el.parentElement === parent)
        el.remove()
      },
      revert: () => {
        assert(parent.isConnected && !el.parentNode)
        parent.insertBefore(el, next?.parentElement === parent ? next : null)
      },
    })
  }
  function markup() {
    const inert = document.implementation.createHTMLDocument('')
    const clone = inert.importNode(current, true)
    clone.querySelectorAll('[data-lens-ui]').forEach((n) => n.remove())
    for (const n of [clone, ...clone.querySelectorAll('input,textarea,option,meta,iframe')]) {
      if (n.matches('input,textarea,option,meta,iframe'))
        for (const k of ['value', 'selected', 'checked', 'srcdoc', 'content']) n.removeAttribute(k)
      if (n.localName === 'textarea') n.textContent = ''
    }
    const html = clone.outerHTML
    const pre = node('pre', '', html.slice(0, 50000) + (html.length > 50000 ? '\n…' : ''))
    box.append(
      pre,
      group(
        'row spread',
        button('Выделить HTML', () => {
          const sel = getSelection(),
            range = document.createRange()
          range.selectNodeContents(pre)
          sel.removeAllRanges()
          sel.addRange(range)
          pre.focus()
        }),
        button('CSS-путь', () => {
          pre.textContent = path(current)
        }),
        button('Обновить', render),
      ),
    )
  }
  function editText() {
    if (!editable(current) || current.matches('input, textarea, select, option') || current.isContentEditable)
      return box.append(node('p', 'sub', 'Для этого узла текстовая правка недоступна.'))
    const text = Array.from(current.childNodes)
      .filter((n) => n.nodeType === 3 && n.data.trim())
      .slice(0, 15)
    if (!text.length && current.children.length)
      return box.append(
        node('p', 'sub', 'Текст находится во вложенном элементе. Выберите его во вкладке «Дерево».'),
      )
    if (!text.length && current.matches('area,br,hr,img,iframe,canvas,embed,object,video,audio'))
      return box.append(node('p', 'sub', 'У элемента нет текстового содержимого.'))
    for (const n of text.length ? text : [null]) {
      if (n && n.length > 12000) {
        box.append(node('p', 'sub', 'Узел длиннее 12 000 символов.'))
        continue
      }
      const el = current,
        before = n?.data ?? '',
        field = input(before, 'Новый текст', 'textarea')
      field.maxLength = 12000
      box.append(
        field,
        button(
          'Применить текст',
          () => {
            const value = field.value
            if (value === before) return message('Изменений нет.')
            const target = n || document.createTextNode(value)
            remember({
              el,
              apply: () => {
                assert(el.isConnected)
                if (n) {
                  assert(n.parentNode === el && n.data === before)
                  n.data = value
                } else el.append(target)
              },
              revert: () => {
                assert(target.parentNode === el && target.data === value)
                if (n) n.data = before
                else target.remove()
              },
            })
          },
          'primary',
        ),
      )
    }
  }
  function editAttributes() {
    const select = node('select')
    for (const key of ['class', 'id', 'title', 'alt', 'aria-label', 'role', 'lang', 'dir'])
      select.append(new Option(key, key))
    const field = input('', 'Значение')
    const update = () => {
      field.value = current.getAttribute(select.value) || ''
    }
    select.onchange = update
    update()
    box.append(
      group('row', select, field),
      group(
        'actions',
        button('Применить', () => attr(select.value, field.value), 'primary', !editable(current)),
        button('Убрать атрибут', () => attr(select.value, null), 'danger', !editable(current)),
      ),
    )
  }
  function rulesPanel() {
    const el = current,
      style = getComputedStyle(el)
    const list = node('div', '')
    const bounds = node('div', 'props')
    for (const key of ['margin', 'border-width', 'padding', 'width', 'height', 'box-sizing']) {
      bounds.append(node('code', '', key), node('code', '', style.getPropertyValue(key)))
    }
    box.append(
      node('div', 'label', 'Размеры и отступы'),
      bounds,
      node('div', 'label', 'Селекторы, подходящие элементу'),
      list,
    )
    let visited = 0,
      count = 0,
      blocked = 0
    const seen = new Set()
    function inspect(sheet, label, depth = 0) {
      if (!sheet || seen.has(sheet) || depth > 8 || visited >= 4500 || count >= 60) return
      seen.add(sheet)
      try {
        if (sheet.disabled) return
        if (sheet.href) label = new URL(sheet.href, location.href).pathname.split('/').pop() || 'CSS'
        const items = sheet.cssRules
        if (!items) return
        for (const rule of items) {
          if (++visited > 4500 || count >= 60) return
          if (rule.selectorText) {
            let found = false
            try {
              found = el.matches(rule.selectorText)
            } catch {}
            if (found) {
              list.append(node('div', 'sub space', label), node('pre', '', rule.cssText.slice(0, 3500)))
              count++
            }
          } else if (rule.styleSheet) inspect(rule.styleSheet, label, depth + 1)
          else if (rule.cssRules)
            inspect(rule, label + ' · ' + String(rule.conditionText || 'группа').slice(0, 100), depth + 1)
        }
      } catch {
        blocked++
      }
    }
    if (el.getAttribute('style'))
      list.append(
        node('div', 'sub', 'Атрибут style'),
        node('pre', '', el.getAttribute('style').slice(0, 3500)),
      )
    for (const sheet of document.styleSheets) inspect(sheet, '<style>')
    for (const sheet of document.adoptedStyleSheets || []) inspect(sheet, 'CSSStyleSheet')
    box.append(
      node(
        'div',
        'sub space',
        'Совпадений ' +
          count +
          ' · недоступно таблиц ' +
          blocked +
          '. Показаны совпадения селекторов, включая неактивные условия. Итоговые значения во вкладке CSS.' +
          (visited >= 4500 || count >= 60 ? ' Достигнут лимит.' : ''),
      ),
    )
  }
  function styling() {
    const computed = getComputedStyle(current),
      select = node('select'),
      field = input('', 'Значение CSS')
    const grid = node('div', 'props')
    const props = [
      'color',
      'background-color',
      'display',
      'visibility',
      'opacity',
      'font-size',
      'font-weight',
      'line-height',
      'text-align',
      'width',
      'height',
      'padding',
      'margin',
      'border',
      'border-radius',
      'position',
      'z-index',
      'overflow',
      'transform',
      'filter',
      'gap',
    ]
    const set = () => {
      field.value = current.style?.getPropertyValue(select.value) || computed.getPropertyValue(select.value)
    }
    for (const key of props) {
      select.append(new Option(key, key))
      const label = node('code', '', key)
      label.onclick = () => {
        select.value = key
        set()
        field.focus()
      }
      grid.append(label, node('code', '', computed.getPropertyValue(key)))
    }
    select.onchange = set
    set()
    box.append(
      group('row', select, field),
      group(
        'actions',
        button('Применить CSS', () => css(select.value, field.value.trim()), 'primary', !editable(current)),
        button('Убрать свойство', () => css(select.value, ''), '', !editable(current)),
        button('Правила CSS', () => {
          mode = 'rules'
          render()
        }),
      ),
      node('div', 'label', 'Вычисленные стили'),
      grid,
    )
  }
  function tree() {
    const field = input(search, 'Поиск по CSS-селектору')
    const list = node('div', '')
    const jump = (n) => {
      select(n, 'tree', true)
      n.scrollIntoView({ block: 'center', behavior: 'instant' })
    }
    const row = (n, prefix) => button(prefix + name(n), () => jump(n), 'item')
    const find = () => {
      search = field.value.trim()
      if (!search) return render()
      if (search.length > 200) return message('Сократите запрос.')
      try {
        const nodes = document.querySelectorAll(search)
        list.replaceChildren(node('div', 'sub', 'Найдено: ' + nodes.length + ' · до 80 элементов'))
        for (let i = 0; i < Math.min(nodes.length, 80); i++)
          if (!ours(nodes[i])) list.append(row(nodes[i], '‹› '))
      } catch {
        message('Проверьте синтаксис CSS-селектора.')
      }
    }
    field.onkeydown = (e) => {
      if (e.key === 'Enter') find()
    }
    box.append(group('row', field, button('Найти', find)), list)
    const p = current.parentElement
    if (p) list.append(row(p, '↑ '))
    list.append(node('div', 'label', name(current) + ' · ' + current.childElementCount + ' внутри'))
    for (const n of Array.from(current.children).slice(0, 80)) if (!ours(n)) list.append(row(n, '↳ '))
  }
  function render() {
    if (!current?.isConnected) return pick()
    const el = current,
      r = el.getBoundingClientRect()
    const selectPage = (id) => {
      mode = id
      render()
    }
    box.className = 'box ' + dock
    box.replaceChildren(
      group(
        'row head',
        group(
          'grow',
          node('div', 'chip cut', name(el)),
          node(
            'div',
            'sub cut',
            Math.round(r.width) + ' × ' + Math.round(r.height) + ' px · ' + getComputedStyle(el).display,
          ),
        ),
        button('Выбрать', pick, 'primary'),
        button(dock === 'top' ? '↓' : '↑', () => {
          dock = dock === 'top' ? 'bottom' : 'top'
          box.className = 'box ' + dock
        }),
        button('✕', close),
      ),
    )
    const tabs = group('tabs')
    for (const [id, title] of [
      ['html', 'HTML'],
      ['tree', 'Дерево'],
      ['text', 'Текст'],
      ['css', 'CSS'],
      ['attrs', 'Атрибуты'],
      ['rules', 'Правила'],
    ])
      tabs.append(button(title, () => selectPage(id), mode === id ? 'chosen' : ''))
    const warning = node('div', 'warn', notice)
    if (!notice) warning.style.display = 'none'
    box.append(
      group(
        'actions',
        button('Скрыть', () => css('display', 'none'), '', !editable(el)),
        button('Удалить', remove, 'danger', !editable(el)),
        button('↶ ' + history.length, () => travel(true), '', !history.length),
        button('↷ ' + future.length, () => travel(false), '', !future.length),
      ),
      warning,
      tabs,
    )
    ;({ html: markup, tree, text: editText, css: styling, attrs: editAttributes, rules: rulesPanel })[mode]()
    if (mode === 'html')
      box.append(node('div', 'sub space', 'Правки действуют в этой странице до обновления.'))
    box.scrollTop = 0
    position()
  }
  Object.defineProperty(globalThis, '__lensWorkbench', {
    value: (cmd) => {
      if (cmd === 'close') {
        close()
        return
      }
      if (cmd === 'tree') select(document.body, 'tree')
      else if (cmd === 'undo' && history.length) travel(true)
      else pick()
    },
  })
})()
