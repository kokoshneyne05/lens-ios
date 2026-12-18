import { parse } from 'acorn'

// Parse the metadata as data. Nothing here is an installer or calls a userscript API.
export function permissions(file, id) {
  const block = /^\/\/\s*==UserScript==[ \t]*\r?\n([\s\S]*?)^\/\/\s*==\/UserScript==/m.exec(
    file.text.slice(0, 32768),
  )
  if (!block) return null
  const rows = []
  for (const m of block[1].matchAll(/^\/\/[ \t]*@([\w:-]+)[ \t]*([^\r\n]*)/gm)) {
    if (rows.length >= 80) break
    const key = m[1],
      value = m[2].trim().slice(0, 300)
    const flag =
      (key === 'grant' && value !== 'none') ||
      ['connect', 'require', 'resource'].includes(key) ||
      (['include', 'match'].includes(key) && /^(?:\*|<all_urls>|https?:\/\/\*)/.test(value))
    rows.push({ key, value, flag })
  }
  return { file: id, rows }
}

function property(n) {
  if (n?.type !== 'MemberExpression') return
  return n.computed ? (n.property.type === 'Literal' ? n.property.value : undefined) : n.property.name
}
function name(n, depth = 0) {
  if (!n || depth > 5) return ''
  if (n.type === 'Identifier') return n.name
  if (n.type === 'ChainExpression') return name(n.expression, depth + 1)
  if (n.type === 'MemberExpression' && typeof property(n) === 'string') {
    const base = name(n.object, depth + 1)
    if (base) return base + '.' + property(n)
  }
  return ''
}
const known = new Set([
  'navigator.standalone',
  'navigator.onLine',
  'navigator.language',
  'navigator.platform',
  'navigator.maxTouchPoints',
  'innerWidth',
  'screen.width',
  'DeviceMotionEvent',
  'DeviceOrientationEvent',
  'navigator.geolocation',
])
const ops = new Set(['&&', '||', '===', '!==', '<', '<=', '>', '>='])
function expr(n, depth = 0) {
  if (!n || depth > 9) return null
  if (
    n.type === 'Literal' &&
    ['string', 'number', 'boolean'].includes(typeof n.value) &&
    String(n.value).length < 120
  )
    return ['literal', n.value]
  if (n.type === 'UnaryExpression' && n.operator === '!') {
    const value = expr(n.argument, depth + 1)
    return value ? ['!', value] : null
  }
  if (['LogicalExpression', 'BinaryExpression'].includes(n.type) && ops.has(n.operator)) {
    const a = expr(n.left, depth + 1),
      b = expr(n.right, depth + 1)
    return a && b ? [n.operator, a, b] : null
  }
  if (
    property(n) === 'matches' &&
    n.object.type === 'CallExpression' &&
    /^(window\.)?matchMedia$/.test(name(n.object.callee))
  ) {
    const value = n.object.arguments[0]?.value
    if (
      typeof value === 'string' &&
      /^\(\s*(?:display-mode\s*:\s*(?:browser|standalone)|prefers-color-scheme\s*:\s*(?:dark|light))\s*\)$/.test(
        value,
      )
    )
      return ['media', value.replace(/\s/g, '')]
  }
  const key = name(n).replace(/^window\./, '')
  if (known.has(key)) return ['read', key]
  return null
}

export function inspectJS(code, file, start, report) {
  if (!code.trim()) return
  if (code.length > 1500000 || report.scannedBlocks >= 100) {
    report.notes.push('Часть JavaScript проверена только текстовыми правилами из-за размера.')
    return
  }
  report.scannedBlocks++
  let ast
  try {
    ast = parse(code, {
      ecmaVersion: 'latest',
      sourceType: 'script',
      allowImportExportEverywhere: true,
      allowHashBang: true,
      allowAwaitOutsideFunction: true,
      allowReturnOutsideFunction: true,
      locations: true,
    })
  } catch {
    report.notes.push('Часть JavaScript не удалось разобрать. Для неё применены текстовые правила.')
    return
  }
  const stack = [ast]
  let visited = 0
  while (stack.length) {
    const node = stack.pop()
    if (++visited > 140000) {
      report.notes.push('Достигнут лимит узлов JavaScript.')
      break
    }
    if (
      (node.type === 'IfStatement' || node.type === 'ConditionalExpression') &&
      report.conditions.length < 80
    ) {
      const t = node.test
      if (t.end - t.start <= 320) {
        const tree = expr(t)
        if (
          tree &&
          ['&&', '||', '!', '!=='].includes(tree[0]) &&
          JSON.stringify(tree).match(/\["(?:read|media)",/)
        )
          report.conditions.push({
            tree,
            label: code.slice(t.start, t.end),
            file,
            line: start.line + t.loc.start.line - 1,
          })
      }
    }
    if (node.type === 'CallExpression' && report.fragments.length < 40) {
      const key = name(node.callee).replace(/^(window|globalThis)\./, '')
      const arg = node.arguments[0]
      if (
        ['atob', 'decodeURIComponent', 'String.fromCharCode'].includes(key) &&
        node.end - node.start <= 24000
      ) {
        let text
        try {
          if (
            key === 'String.fromCharCode' &&
            node.arguments.length <= 1024 &&
            node.arguments.every(
              (a) => a.type === 'Literal' && Number.isInteger(a.value) && a.value >= 0 && a.value < 65536,
            )
          ) {
            text = String.fromCharCode(...node.arguments.map((a) => a.value))
          } else if (
            arg?.type === 'Literal' &&
            typeof arg.value === 'string' &&
            node.arguments.length === 1
          ) {
            if (key === 'decodeURIComponent') text = decodeURIComponent(arg.value)
            if (key === 'atob')
              text = new TextDecoder('utf-8', { fatal: true }).decode(
                Uint8Array.from(atob(arg.value), (c) => c.charCodeAt(0)),
              )
          }
        } catch {}
        if (text && !text.includes('\0'))
          report.fragments.push({ file, line: start.line + node.loc.start.line - 1, method: key, text })
      }
    }
    for (const child of Object.values(node)) {
      if (Array.isArray(child)) {
        for (let i = child.length - 1; i >= 0; i--) if (child[i]?.type) stack.push(child[i])
      } else if (child?.type) stack.push(child)
    }
  }
}
