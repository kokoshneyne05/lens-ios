import { build } from 'esbuild'
import { copyFileSync, mkdirSync, readFileSync, writeFileSync, readdirSync, existsSync } from 'node:fs'
const root = 'Lens/Inspector/'
mkdirSync(root, { recursive: true })
const options = {
  bundle: true,
  minify: true,
  charset: 'utf8',
  target: 'safari16.4',
  platform: 'browser',
  legalComments: 'inline',
}
const worker = await build({ ...options, entryPoints: ['src/worker.js'], write: false })
await build({
  ...options,
  entryPoints: ['src/ui.js'],
  outfile: root + 'inspector.js',
  define: { __worker__: JSON.stringify(worker.outputFiles[0].text) },
})
for (const name of ['index.html', 'style.css']) copyFileSync('src/' + name, root + name)
for (const subset of ['latin', 'cyrillic']) {
  copyFileSync(
    'node_modules/@fontsource-variable/manrope/files/manrope-' + subset + '-wght-normal.woff2',
    root + 'sans-' + subset + '.woff2',
  )
  copyFileSync(
    'node_modules/@fontsource/ibm-plex-mono/files/ibm-plex-mono-' + subset + '-400-normal.woff2',
    root + 'mono-' + subset + '.woff2',
  )
}
const notices = []
for (const dep of [...Object.keys(JSON.parse(readFileSync('package.json')).dependencies), 'entities']) {
  const dir = 'node_modules/' + dep
  if (!existsSync(dir)) continue
  const path = readdirSync(dir).find((p) => /^(licen[cs]e|ofl)(\.|$)/i.test(p))
  if (path) notices.push(dep + '\n' + readFileSync(dir + '/' + path, 'utf8'))
}
writeFileSync(root + 'Licenses.txt', notices.join('\n\n'))
