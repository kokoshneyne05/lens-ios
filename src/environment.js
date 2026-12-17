// Deliberately finite simulator. It interprets only these atomic checks, never a program.
export const profiles = {
  iPhone: { width: 390, touch: 5, platform: 'iPhone', token: 'iPhone' },
  iPad: { width: 820, touch: 5, platform: 'MacIntel', token: 'Macintosh' },
  Mac: { width: 1440, touch: 0, platform: 'MacIntel', token: 'Macintosh' },
}
export const defaults = {
  device: 'iPhone',
  standalone: false,
  motion: false,
  location: false,
  dark: true,
  online: true,
  width: 390,
  touch: 5,
  language: 'ru-RU',
}
export function simulate(files, p) {
  const model = profiles[p.device] || profiles.iPhone
  const tests = [
    [/navigator\.standalone\b/g, () => p.standalone],
    [
      /display-mode\s*:\s*(standalone|browser)/gi,
      (m) => p.standalone === (m[1].toLowerCase() === 'standalone'),
    ],
    [/prefers-color-scheme\s*:\s*(dark|light)/gi, (m) => p.dark === (m[1].toLowerCase() === 'dark')],
    [/\bnavigator\.onLine\b/g, () => p.online],
    [/\b(?:DeviceMotionEvent|DeviceOrientationEvent)\b/g, () => p.motion],
    [/navigator\.geolocation\b/g, () => p.location],
    [
      /\b(?:window\.)?(innerWidth|screen\.width|navigator\.maxTouchPoints)\s*(>=|<=|>|<|===|==)\s*(\d{1,5})\b/g,
      (m) => {
        const a = m[1].includes('Touch') ? p.touch : p.width,
          b = Number(m[3])
        return { '>=': a >= b, '<=': a <= b, '>': a > b, '<': a < b, '==': a === b, '===': a === b }[m[2]]
      },
    ],
    [/navigator\.language\s*={2,3}\s*['"]([a-z-]+)['"]/gi, (m) => p.language === m[1]],
    [
      /\b(min|max)-width\s*:\s*(\d{1,5})px/gi,
      (m) => (m[1].toLowerCase() === 'min' ? p.width >= Number(m[2]) : p.width <= Number(m[2])),
    ],
    [/navigator\.platform\s*={2,3}\s*['"](iPhone|iPad|MacIntel)['"]/g, (m) => model.platform === m[1]],
    [/navigator\.userAgent\.includes\(\s*['"](iPhone|iPad|Macintosh)['"]\s*\)/g, (m) => model.token === m[1]],
  ]
  const results = []
  files.forEach(({ text }, file) => {
    for (const [regex, resolve] of tests) {
      if (results.length >= 80) return
      for (const m of text.matchAll(regex)) {
        const line = (text.slice(0, m.index).match(/\n/g) || []).length + 1
        results.push({ file, line, label: m[0], value: resolve(m) })
        if (results.length >= 80) return
      }
    }
  })
  return results
}

// An interpreter for the finite data format produced in review.js. No source evaluation.
export function compareModes(tree, p) {
  const values = {
    'navigator.onLine': p.online,
    'navigator.language': p.language,
    'navigator.platform': profiles[p.device].platform,
    'navigator.maxTouchPoints': p.touch,
    innerWidth: p.width,
    'screen.width': p.width,
    DeviceMotionEvent: p.motion,
    DeviceOrientationEvent: p.motion,
    'navigator.geolocation': p.location,
  }
  function evaluate([op, x, y], mode) {
    if (op === 'literal') return x
    if (op === 'read') return x === 'navigator.standalone' ? mode : values[x]
    if (op === 'media')
      return (
        x === '(display-mode:' + (mode ? 'standalone' : 'browser') + ')' ||
        x === '(prefers-color-scheme:' + (p.dark ? 'dark' : 'light') + ')'
      )
    const a = evaluate(x, mode)
    if (op === '!') return !a
    const b = evaluate(y, mode)
    switch (op) {
      case '&&':
        return a && b
      case '||':
        return a || b
      case '===':
        return a === b
      case '!==':
        return a !== b
      case '>':
        return a > b
      case '>=':
        return a >= b
      case '<':
        return a < b
      case '<=':
        return a <= b
    }
  }
  return [!!evaluate(tree, false), !!evaluate(tree, true)]
}
