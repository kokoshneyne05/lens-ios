// Passive grouping of records that the caller already has. Never fetch inferred URLs.
export function gameAsset(row) {
  const name = row.url || ''
  if (/\.wasm(?:\.(?:br|gz|unityweb))?$/i.test(name)) return 'WASM'
  if (/\.(?:unityweb|data|bundle|pck|pak|mem|assets|unity3d|bin|dat|ab)(?:\.(?:br|gz))?$/i.test(name))
    return 'Данные игры'
  if (/\.(?:zip|gz|br|7z|xz|zst|rar)$/i.test(name)) return 'Архив'
  if (row.type === 'JS' || row.source === 'script') return 'JS'
  if (/\.(?:mp3|wav|ogg|mp4|m4a|webm|aac|m3u8|ts)$/i.test(name)) return 'Медиа'
  return row.type || ''
}
// The catalogue also puts its own images, styles and scripts under /games/.
// Infer a title's directory from an actual document, never a resource name alone.
function gameRoot(url) {
  const match = /^(https?:\/\/[^/]+\/games\/[^/]+)(?:\/|$)/i.exec(url || '')
  return match?.[1] || ''
}
export function gameActivity(report) {
  const frames = new Set()
  const roots = new Set()
  function remember(url) {
    const root = gameRoot(url)
    if (root) roots.add(root)
    return !!root
  }
  for (const f of report.frames) if (remember(f.url) || frames.has(f.parent)) frames.add(f.id)
  for (const ref of report.references) if (ref.source === 'iframe') remember(ref.url)
  for (const r of report.entries) if (r.source === 'navigation') remember(r.url)
  if (!roots.size) for (const r of report.entries) if (r.source === 'iframe') remember(r.url)
  const inside = (url) => roots.has(gameRoot(url))
  const rows = new Set()
  let transferred = null,
    scripts = 0,
    assets = 0,
    missing = 0,
    errors = 0,
    child = 0
  for (const row of report.entries) {
    if (!frames.has(row.frame) && !inside(row.from) && !inside(row.url)) continue
    rows.add(row)
    if (row.frame) child++
    if (row.status >= 400) errors++
    if (!row.status) missing++
    if (row.transfer != null) transferred = (transferred ?? 0) + row.transfer
    const type = gameAsset(row)
    if (type === 'JS') scripts++
    if (['WASM', 'Данные игры', 'Архив'].includes(type)) assets++
  }
  return { roots, rows, transferred, scripts, assets, missing, errors, child, frames }
}
export function groupsByHost(rows) {
  const groups = new Map()
  for (const { r, i } of rows) {
    const host = r.host || '(без хоста)'
    if (!groups.has(host)) groups.set(host, { host, first: i, count: 0, bytes: null, errors: 0 })
    const group = groups.get(host)
    group.count++
    if (r.transfer != null) group.bytes = (group.bytes ?? 0) + r.transfer
    if (r.status >= 400) group.errors++
  }
  return [...groups.values()].sort((a, b) => b.count - a.count || (b.bytes ?? 0) - (a.bytes ?? 0))
}
