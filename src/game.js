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
const playPath = (value) => /^https?:\/\/[^/]+\/games\/[^/]+(?:\/|$)/i.test(value || '')
export function gameActivity(report) {
  const frames = new Set()
  for (const f of report.frames) if (playPath(f.url) || frames.has(f.parent)) frames.add(f.id)
  const rows = new Set()
  let transferred = null,
    scripts = 0,
    assets = 0,
    missing = 0,
    errors = 0,
    child = 0
  for (const row of report.entries) {
    if (!frames.has(row.frame) && !playPath(row.from) && !playPath(row.url)) continue
    rows.add(row)
    if (row.frame) child++
    if (row.status >= 400) errors++
    if (!row.status) missing++
    if (row.transfer != null) transferred = (transferred ?? 0) + row.transfer
    const type = gameAsset(row)
    if (type === 'JS') scripts++
    if (['WASM', 'Данные игры', 'Архив'].includes(type)) assets++
  }
  return { rows, transferred, scripts, assets, missing, errors, child, frames }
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
