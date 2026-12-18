// Called only by the native file picker in the isolated Lens.Inspection world.
// Uses the active origin's local offline storage. No network or raw database export.
const key = '__lensLocalFileViewV1'
const output = x => JSON.stringify(x)
const stale = () => { throw Error('Storage view expired') }
const close = async state => {
  if (!state) return
  try { await state.reader?.cancel() } catch {}
  state.db?.close()
  if (globalThis[key] === state) delete globalThis[key]
}
if (action === 'close') {
  if (globalThis[key]?.session === session) await close(globalThis[key])
  return output({})
}
if (!isSecureContext || location.protocol !== 'https:' || window !== window.top) stale()
const allowed = value => {
  if (typeof value !== 'string' || value.length > 700) return null
  let path
  try { path = decodeURIComponent(value.replace(/^\/+/, '')) } catch { return null }
  if (!path || new TextEncoder().encode(path).length > 660 ||
      /[\x00-\x1f\x7f:\\?#]/.test(path) ||
      path.split('/').some(s => !s || s === '.' || s === '..' || new TextEncoder().encode(s).length > 255) ||
      /(^|[/_.-])(auth|token|passwords?|cookies?|credentials?|session|accounts?|login|secret|profile|api)([/_.-]|$)/i.test(path)) return null
  if (!/(?:^|\/)install-manifest\.json$/i.test(path) &&
      !/\.(?:m?js|css|wasm|bin|mem|data|pck|pak|bundle|assets?|resS?|unityweb|unity3d|unityfs|resource|rpgmvp|rpgmvo|atlas|ktx2?|dds|basis|glb|gltf|obj|fbx|mesh|shader|vert|frag|png|jpe?g|gif|webp|avif|ico|ogg|mp3|wav|m4a|aac|opus|webm|mp4|woff2?|ttf|otf|zip|7z|dat)(?:\.(?:gz|br|zst))?$/i.test(path)) return null
  return path
}
const cachePath = request => {
  const u = new URL(request.url)
  return request.method === 'GET' && u.origin === location.origin && !u.username && !u.password &&
    !request.headers.has('authorization') && allowed(u.pathname)
}
const openExisting = name => new Promise((resolve,reject) => {
  const r = indexedDB.open(name)
  let expired = false
  const stop = () => { expired = true; reject(Error('Unavailable database')) }
  r.onupgradeneeded = () => { r.transaction.abort(); stop() }
  r.onerror = r.onblocked = stop
  r.onsuccess = () => {
    const db = r.result
    if (expired) return db.close()
    db.onversionchange = () => db.close()
    resolve(db)
  }
})
const databaseKeys = (db,store,after) => new Promise((resolve,reject) => {
  const tx = db.transaction(store,'readonly')
  const r = tx.objectStore(store).getAllKeys(after == null ? undefined : IDBKeyRange.lowerBound(after,true),128)
  tx.onabort = r.onerror = () => reject(Error('Key read failed'))
  r.onsuccess = () => resolve(r.result)
})
const binary = (db,store,k) => new Promise((resolve,reject) => {
  const tx = db.transaction(store,'readonly')
  const r = tx.objectStore(store).get(k)
  tx.onabort = r.onerror = () => reject(Error('File read failed'))
  r.onsuccess = () => {
    const item = r.result
    // Accept only binary file values at recognizable static file paths.
    // Unity and Emscripten often wrap their bytes in a single data/contents field.
    for (const data of [item,item?.contents,item?.data,item?.blob]) {
      if (data instanceof Blob) return resolve(data)
      if (data instanceof ArrayBuffer || ArrayBuffer.isView(data)) return resolve(new Blob([data]))
    }
    resolve(null)
  }
})
if (action === 'list') {
  await close(globalThis[key])
  const groups = [], warnings = []
  const state = {session,groups,origin:location.origin}
  globalThis[key] = state
  const label = s => String(s).replace(/[\x00-\x1f]/g,' ').slice(0,100)
  try {
    for (const name of await caches.keys()) {
      if (!await caches.has(name)) continue
      const cache = await caches.open(name)
      const byFolder = new Map()
      for (const r of await cache.keys()) {
        const path = cachePath(r)
        if (!path) continue
        const folder = path.match(/^games\/[^/]+\//i)?.[0] || ''
        if (!byFolder.has(folder)) byFolder.set(folder,0)
        byFolder.set(folder,byFolder.get(folder)+1)
      }
      for (const [folder,count] of byFolder) {
        groups.push({name,kind:'cache',folder,title:label(name)+(folder?' · '+label(folder):''),count})
      }
    }
  } catch { warnings.push('Cache Storage недоступен') }
  try {
    for (const entry of await indexedDB.databases()) {
      if (!entry.name) continue
      let db
      try {
        db = await openExisting(entry.name)
        for (const store of db.objectStoreNames) {
          if (/auth|credential|password|token|session|cookie|secret/i.test(store)) continue
          groups.push({kind:'db',name:entry.name,store,title:label(entry.name)+' / '+label(store)})
        }
      } catch { warnings.push('База занята или недоступна') }
      finally { db?.close() }
    }
  } catch { warnings.push('Список IndexedDB недоступен') }
  return output({groups:groups.map(({kind,title,count},id)=>({id,kind,title,count})),warnings})
}
const state = globalThis[key]
if (!state || session !== state.session || location.origin !== state.origin) stale()
if (action === 'start') {
  const group = state.groups[selection]
  if (!group || state.group) stale()
  Object.assign(state,{group,skipped:0,next:0,keys:[]})
  if (group.kind === 'cache') {
    if (!await caches.has(group.name)) stale()
    state.cache = await caches.open(group.name)
    state.keys = (await state.cache.keys()).filter(r=>{
      const path = cachePath(r)
      return path && (path.match(/^games\/[^/]+\//i)?.[0] || '') === group.folder
    })
  } else {
    state.db = await openExisting(group.name)
    if (!state.db.objectStoreNames.contains(group.store)) stale()
  }
  return output({})
}
if (action !== 'read' || !state.group) stale()
const next = async () => {
  const s = state
  if (s.group.kind === 'cache') {
    if (s.next === s.keys.length) return false
    const request = s.keys[s.next++]
    const path = cachePath(request)
    const result = await s.cache.match(request)
    if (!result || !result.ok || result.status === 206 || result.redirected ||
        !['basic','default'].includes(result.type) || !result.body ||
        (result.url && new URL(result.url).origin !== location.origin) ||
        /no-store|private/i.test(result.headers.get('cache-control') || '') ||
        /text\/html/i.test(result.headers.get('content-type') || '')) return null
    s.path = path.slice(s.group.folder.length)
    s.reader = result.body.getReader()
  } else {
    if (s.next === s.keys.length) {
      s.keys = await databaseKeys(s.db,s.group.store,s.after)
      if (!s.keys.length) return false
      s.next = 0
      s.after = s.keys[s.keys.length-1]
    }
    const k = s.keys[s.next++]
    const path = allowed(k)
    if (!path) return null
    const blob = await binary(s.db,s.group.store,k)
    if (!blob) return null
    s.path = path
    s.reader = blob.stream().getReader()
  }
  return true
}
const encode = data => {
  let result = ''
  for (let i=0;i<data.length;i+=16384) result += String.fromCharCode(...data.subarray(i,i+16384))
  return btoa(result)
}
const chunks = []
let budget = 384 * 1024
for (let work=0;work<48 && budget>0;work++) {
  if (!state.reader) {
    const opened = await next()
    if (opened === false) return output({done:true,chunks,skipped:state.skipped})
    if (!opened) { state.skipped++; continue }
  }
  const path = state.path
  state.path = undefined
  if (!state.rest?.byteLength) {
    const read = await state.reader.read()
    if (read.done) {
      state.reader.releaseLock()
      state.reader = null
      chunks.push({path,end:true})
      continue
    }
    state.rest = read.value
  }
  const piece = state.rest.subarray(0,budget)
  state.rest = state.rest.subarray(piece.byteLength)
  if (state.rest.byteLength === 0) state.rest = null
  chunks.push({path,data:encode(piece)})
  budget -= piece.byteLength
}
return output({done:false,chunks,skipped:state.skipped})
