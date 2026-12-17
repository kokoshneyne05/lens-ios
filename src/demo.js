export const demo = {
  kind: 'snapshot',
  url: 'https://demo.test/catalog',
  html: `<!doctype html>
<html lang="ru">
<head>
  <meta charset="utf-8">
  <title>Учебная витрина</title>
  <link rel="stylesheet" href="/site.css">
  <script defer src="/bundle.js"></script>
</head>
<body>
  <main><h1>Каталог</h1><img src="/cover.webp" alt=""></main>
  <iframe src="/frame" hidden></iframe>
  <script>
    const note = atob('SGVsbG8sIExlbnMh');
    if (navigator.standalone && window.innerWidth < 430) console.log(note);
    if (window.innerWidth < 400) console.log("mobile");
  </script>
</body>
</html>`,
  cached: [
    {
      role: 'cache',
      url: 'https://demo.test/bundle.js',
      name: 'bundle.js',
      text: `// Учебный пример. Анализируется как текст.
function example() {
  const result = eval("2 + 2");
  return result;
}
if (navigator.maxTouchPoints > 0) console.log("touch");`,
    },
    {
      role: 'cache',
      url: 'https://demo.test/site.css',
      name: 'site.css',
      text: '@media (display-mode: standalone) { main { padding: 18px; } }',
    },
  ],
  journal: {
    events: [
      { kind: 'add', tag: 'script', url: 'https://demo.test/bundle.js', ms: 65 },
      { kind: 'add', tag: 'iframe', url: 'https://demo.test/frame', ms: 120 },
      { kind: 'add', tag: 'script', length: 136, ms: 128 },
      { kind: 'add', tag: 'iframe', url: 'https://demo.test/promo', ms: 210 },
      { kind: 'policy', tag: 'frame-src', url: 'https://demo.test/promo', ms: 212 },
      { kind: 'remove', tag: 'iframe', url: 'https://demo.test/promo', ms: 250 },
    ],
  },
  resources: [
    ['catalog', 'navigation', 0, 120, 1640],
    ['site.css', 'link', 85, 145, 620],
    ['bundle.js', 'script', 96, 221, 3802],
    ['cover.webp', 'img', 107, 364, 52680],
    ['frame', 'iframe', 120, 155, 900],
    ['data.json', 'fetch', 333, 106, 3620],
  ].map(([path, source, start, duration, bytes]) => ({
    url: (path === 'data.json' ? 'https://api.demo.test/' : 'https://demo.test/') + path,
    protocol: path === 'data.json' ? 'h3' : 'h2',
    delivery: path === 'site.css' ? 'cache' : '',
    worker: path === 'bundle.js',
    wait: 32,
    dns: 4,
    connect: 18,
    tls: 11,
    transfer: path === 'site.css' ? null : bytes,
    source,
    start,
    duration,
    bytes,
    status: 200,
  })),
  traffic: [
    {
      source: 'WebSocket',
      url: 'wss://api.demo.test/events',
      state: 'open',
      start: 710,
      incoming: 8,
      outgoing: 2,
    },
    { source: 'fetch', method: 'GET', url: 'https://api.demo.test/data.json', start: 333, state: 'call' },
  ],
  storage: {
    databases: [
      {
        name: 'catalog',
        version: 2,
        stores: ['items', 'images'],
        schema: [
          { name: 'items', indices: ['category', 'price'], count: 42 },
          { name: 'images', indices: [], count: 15 },
        ],
      },
    ],
    caches: [
      { name: 'assets-v2', total: 2, urls: ['https://demo.test/bundle.js', 'https://demo.test/site.css'] },
    ],
    workers: [{ scope: 'https://demo.test/', script: 'https://demo.test/sw.js' }],
    notes: [],
  },
  notes: ['Учебный пример. Адреса и показатели вымышлены.'],
}
