// Executed in Lens.Inspection. Only aggregate metrics, never data values.
const storage = navigator.storage
const stats = {}
const bounded = async (job) => {
  try {
    return await Promise.race([job(), new Promise((resolve) => setTimeout(resolve, 2200))])
  } catch {
    return undefined
  }
}
if (storage) {
  if (requestPersistence && storage.persist) {
    stats.granted = await bounded(() => storage.persist())
  }
  const [values, persistent] = await Promise.all([
    bounded(() => storage.estimate()),
    bounded(() => storage.persisted()),
  ])
  stats.persistent = persistent
  for (const name of ['quota', 'usage']) {
    const n = values?.[name]
    if (Number.isSafeInteger(n) && n >= 0) stats[name] = n
  }
}
return JSON.stringify(stats)
