// Lens built-in adaptation of the supplied Blur-PWA.js. Run manually on the selected page.
(() => {
  'use strict';
  if (window !== top || location.origin !== 'https://gamecloud.uz') return;
  const existing = document.getElementById('blur-zip-tool');
  if (existing) {
    existing.shadowRoot?.querySelector('#open')?.click();
    return;
  }
  const base = location.origin + '/games/blur/';
  const MiB = 1024 * 1024;
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
  const fail = message => { throw new Error(message); };

  // Виртуальная файловая система работает в контексте самой игры.
  function findGame() {
    const queue = new Set([window]);
    for (const w of queue) {
      try {
        const d = w.document;
        for (let i = 0; i < w.frames.length; i++) queue.add(w.frames[i]);
        if (w.location.origin !== location.origin || d.readyState === 'loading') continue;
        const loader = Array.from(d.scripts).some(s =>
          [base + 'vfs.js', base + 'assetstore.js'].includes(s.src.split('?')[0]));
        const loaded = w.performance.getEntriesByType('resource').some(e =>
          e.name.startsWith(base + 'r2/') || e.name.startsWith(base + 'assets/install-manifest.json'));
        if (w.location.pathname !== '/games/blur/menu.html' && !loader && !loaded) continue;
        if (loaded || d.readyState === 'complete') return w;
      } catch (e) {
        if (e.name !== 'SecurityError') throw e;
      }
    }
  }

  // ZIP без сжатия. Храним только одну часть. CRC-32 считаем блоками.
  const table = Uint32Array.from({length: 256}, (_, i) => {
    let v = i;
    for (let j = 0; j < 8; j++) v = (v >>> 1) ^ ((v & 1) ? 0xedb88320 : 0);
    return v;
  });
  async function crc32(blob) {
    let v = -1;
    for (let i = 0; i < blob.size; i += MiB) {
      const buf = new Uint8Array(await blob.slice(i, i + MiB).arrayBuffer());
      for (let j = 0; j < buf.length; j++) v = (v >>> 8) ^ table[(v ^ buf[j]) & 255];
    }
    return (v ^ -1) >>> 0;
  }
  function zipWriter() {
    const parts = [], directory = [], encoder = new TextEncoder();
    let offset = 0, indexSize = 0;
    return {
      async add(path, blob) {
        const name = encoder.encode(path);
        if (name.length > 65535 || directory.length >= 65534 || offset + blob.size > 0xf0000000)
          fail('Слишком большой архив. Уменьшите размер части.');
        const crc = await crc32(blob);
        function entry(central) {
          const start = central ? 46 : 30;
          const h = new Uint8Array(start + name.length);
          const view = new DataView(h.buffer);
          const u16 = (p, x) => view.setUint16(p, x, true);
          const u32 = (p, x) => view.setUint32(p, x, true);
          u32(0, central ? 0x02014b50 : 0x04034b50);
          if (central) { u16(4, 20); u32(42, offset); }
          const p = central ? 6 : 4;
          u16(p, 20); u16(p + 2, 0x800); u16(p + 8, 33);
          u32(p + 10, crc); u32(p + 14, blob.size); u32(p + 18, blob.size);
          u16(p + 22, name.length);
          h.set(name, start);
          return h;
        }
        const local = entry(false), central = entry(true);
        directory.push(central);
        indexSize += central.length;
        offset += local.length + blob.size;
        parts.push(local, blob);
      },
      finish(name) {
        const end = new DataView(new ArrayBuffer(22));
        end.setUint32(0, 0x06054b50, true);
        end.setUint16(8, directory.length, true);
        end.setUint16(10, directory.length, true);
        end.setUint32(12, indexSize, true);
        end.setUint32(16, offset, true);
        return new File([...parts, ...directory, end.buffer], name, {type: 'application/zip'});
      }
    };
  }

  const host = document.createElement('div');
  host.id = 'blur-zip-tool';
  host.setAttribute('data-lens-ui', 'blur');
  host.style.cssText = 'all:initial!important;position:fixed!important;z-index:2147483647!important;bottom:max(12px,env(safe-area-inset-bottom))!important;left:max(12px,env(safe-area-inset-left))!important;pointer-events:auto!important';
  const shadow = host.attachShadow({mode:'open'});
  shadow.innerHTML = `
<style>
*{box-sizing:border-box;font:500 15px/1.35 -apple-system,system-ui,sans-serif}
[hidden]{display:none!important}
section{width:min(336px,calc(100vw - 32px));max-height:76vh;overflow:auto;overscroll-behavior:contain;
background:#101820;color:#ecf4ff;border:1px solid #465768;border-radius:20px;padding:14px;box-shadow:0 6px 22px #0005}
header,.row{display:flex;align-items:center;justify-content:space-between;gap:10px}
strong{font-size:18px;font-weight:700}
button,a,input,select{color:white;background:#2c3b4e;min-height:44px;border:0;border-radius:11px;padding:10px;font-size:16px;touch-action:manipulation}
button,a{text-align:center;font-weight:650;cursor:pointer;text-decoration:none}
button:disabled{opacity:.55}
.main{color:#10202c;background:#6be4c2}
#open{box-shadow:0 3px 14px #0005;padding:10px 16px}
#hide{min-width:44px}
.action{display:block;width:100%;margin-top:9px}
label{flex:1;font-size:13px;color:#c0cfdd}
input,select{width:100%;display:block;margin-top:5px}
p{margin:12px 0;color:#e2ecf6;overflow-wrap:anywhere;white-space:pre-line}
progress{width:100%;accent-color:#6be4c2;margin-bottom:8px}
</style>
<button id="open" class="main">Blur ↓</button>
<section hidden>
<header><strong>Blur · Lens</strong><button id="hide" aria-label="Свернуть">−</button></header>
<p role="status">Оставьте меню Blur открытым. Сохраняйте доступные файлы в папку Blur через «Загрузки».</p>
<progress hidden></progress>
<div class="row">
<label>С файла №<input id="first" type="number" inputmode="numeric" min="1" value="1"></label>
<label>Размер части<select><option selected>16</option><option>32</option><option>64</option><option>128</option></select></label>
</div>
<button id="build" class="main action">Собрать ZIP</button>
<button id="cancel" class="action" hidden>Остановить</button>
<a id="save" class="main action" hidden>Сохранить в Lens</a>
<button id="share" class="action" hidden>Поделиться ZIP</button>
<button id="next" class="action" hidden>Сохранено → дальше</button>
</section>`;
  function showPanel() {
    const target = document.fullscreenElement ?? document.documentElement;
    if (target.tagName !== 'IFRAME') target.appendChild(host);
    else document.documentElement.appendChild(host);
  }
  showPanel();
  document.addEventListener('fullscreenchange', showPanel);
  const el = selector => shadow.querySelector(selector);
  const open = el('#open'), panel = el('section'), info = el('p'), progress = el('progress');
  const first = el('#first'), size = el('select'), build = el('#build'), cancel = el('#cancel');
  const save = el('#save'), share = el('#share'), next = el('#next');
  for (const option of size.options) {
    option.value = option.textContent;
    option.textContent += ' МиБ';
  }
  open.onclick = () => { panel.hidden = false; open.hidden = true; };
  el('#hide').onclick = () => { panel.hidden = true; open.hidden = false; };
  const key = 'lens.blur.zip.next.v1';
  let previous;
  try { previous = JSON.parse(localStorage.getItem(key)); } catch {}
  if (Number.isSafeInteger(previous?.first) && previous.first > 1) {
    first.value = previous.first;
    info.textContent = 'Продолжить с файла №' + first.value + ' или укажите другой номер.';
  }
  let stopped, file, end, total, version, url;
  function check() { if (stopped) fail('Остановлено. Уже сохранённые архивы останутся в папке игры.'); }
  cancel.onclick = () => { stopped = true; info.textContent = 'Останавливаюсь после текущего запроса…'; };
  function idle() {
    progress.hidden = cancel.hidden = next.hidden = share.hidden = save.hidden = true;
    first.disabled = size.disabled = build.hidden = false;
    open.textContent = 'Blur ↓';
  }
  async function request(game, path) {
    for (let attempt = 1; attempt <= 3; attempt++) {
      check();
      if (game.location.origin !== location.origin ||
          !new URL(path, game.document.baseURI).href.startsWith(base + 'assets/'))
        fail('Страница игры изменилась. Откройте меню Blur заново.');
      let response;
      try { response = await game.fetch(path); }
      catch (e) {
        if (attempt === 3) fail('Нет ответа от игры. Проверьте сеть и вход в Blur.');
        await sleep(attempt * 1500);
        continue;
      }
      check();
      if (response.status === 401 || response.status === 403)
        fail('Игра отклонила запрос (HTTP ' + response.status + '). Проверьте доступ в GameCloud.');
      if ([408, 500, 502, 503, 504].includes(response.status) && attempt < 3) {
        await sleep(attempt * 1500);
        continue;
      }
      if (!response.ok) fail('HTTP ' + response.status + '. Проверьте вход в игру и повторите позже.');
      if (response.headers.has('x-gc-enc') || /text\/html/i.test(response.headers.get('content-type') ?? ''))
        fail('Нет готового файла. Проверьте, что в приложении открыто меню Blur и вход выполнен.');
      return response;
    }
  }
  build.onclick = async () => {
    const start = Number(first.value);
    const limit = Number(size.value) * MiB;
    stopped = false;
    first.disabled = size.disabled = build.hidden = true;
    cancel.hidden = false;
    let current = 0;
    try {
      if (!Number.isSafeInteger(start) || start < 1) fail('Нумерация начинается с 1.');
      info.textContent = 'Жду меню Blur до двух минут. Панель можно свернуть.';
      const deadline = Date.now() + 120000;
      let game;
      while (!(game = findGame())) {
        check();
        if (Date.now() >= deadline) fail('Меню не найдено. Откройте Blur из каталога GameCloud в этом приложении.');
        await sleep(1000);
      }
      check();
      info.textContent = 'Читаю список файлов…';
      const prefix = new URL('.', game.document.baseURI).href === base ? 'assets/' : base + 'assets/';
      const m = await request(game, prefix + 'install-manifest.json');
      const manifest = await m.json();
      const files = manifest.files;
      if (!Array.isArray(files) || !files.length) fail('Нет списка файлов в манифесте.');
      total = files.length;
      version = String(manifest.id ?? manifest.gen ?? total);
      if (previous && previous.version !== version && start !== 1) {
        first.value = 1;
        fail('Версия Blur поменялась. Начните с первого файла.');
      }
      if (start > total) fail('В этой версии всего ' + total + ' файлов.');
      const zip = zipWriter();
      const names = new Set(['install-manifest.json']);
      if (start === 1) await zip.add('assets/install-manifest.json', new Blob([JSON.stringify(manifest)]));
      let bytes = 0;
      end = start - 1;
      while (end < total) {
        const row = files[end];
        if (!Array.isArray(row)) fail('Некорректная запись №' + (end + 1));
        const [name, length] = row;
        if (typeof name !== 'string' || /[\\:\x00-\x1f]/.test(name) ||
            name.split('/').some(s => !s || s === '.' || s === '..') ||
            !Number.isSafeInteger(length) || length < 0) fail('Недопустимый путь или размер в манифесте.');
        if (end >= start && bytes + length > limit) break;
        const keyName = name.normalize('NFC').toLowerCase();
        if (names.has(keyName)) fail('Повторяющийся путь в ZIP. Проверьте список файлов.');
        names.add(keyName);
        bytes += length;
        end++;
      }
      progress.hidden = false;
      progress.max = end - start + 1;
      progress.value = 0;
      for (let i = start; i <= end; i++) {
        current = i;
        check();
        const [name, length] = files[i - 1];
        info.textContent = 'Часть ' + start + '–' + end + ' из ' + total + ' файлов\n№' + i + ' · ' + name;
        open.textContent = 'Blur ' + i + '/' + total;
        const path = prefix + name.split('/').map(encodeURIComponent).join('/');
        const response = await request(game, path);
        const blob = await response.blob();
        if (blob.size !== length) fail('Получено ' + blob.size + ' байт, ожидалось ' + length + '.');
        check();
        await zip.add('assets/' + name, blob);
        progress.value++;
      }
      check();
      const num = n => String(n).padStart(4, '0');
      file = zip.finish('Blur_' + num(start) + '-' + num(end) + '.zip');
      url = URL.createObjectURL(file);
      save.href = url;
      save.download = file.name;
      cancel.hidden = progress.hidden = true;
      save.hidden = next.hidden = false;
      try { share.hidden = !navigator.canShare?.({files: [file]}); } catch { share.hidden = true; }
      info.textContent = file.name + ' · ' + (file.size / MiB).toFixed(1) +
        ' МиБ\nНажмите «Сохранить в Lens». Проверьте файл в «Ещё → Загрузки» перед переходом дальше.';
      open.textContent = 'ZIP готов';
      next.textContent = end === total ? 'Сохранено · завершить' : 'Сохранено → дальше';
    } catch (e) {
      idle();
      info.textContent = (current ? 'Файл №' + current + '. ' : '') + e.message;
    }
  };
  host.addEventListener('lens-file-ready', (event) => {
    if (!file || event.detail !== file.name) return;
    info.textContent = 'Lens сохранил ' + file.name + ' в папке Blur. Можно перейти дальше.';
  });
  share.onclick = async () => {
    try { await navigator.share({files:[file]}); }
    catch (e) { if (e.name !== 'AbortError') info.textContent = 'Попробуйте кнопку «Сохранить в Lens».'; }
  };
  next.onclick = () => {
    const finished = end === total;
    previous = finished ? null : {version, first:end + 1};
    try {
      if (finished) localStorage.removeItem(key);
      else localStorage.setItem(key, JSON.stringify(previous));
    } catch {}
    first.value = finished ? 1 : end + 1;
    URL.revokeObjectURL(url);
    save.removeAttribute('href');
    file = url = undefined;
    idle();
    info.textContent = finished ? 'Готово. Проверьте части в «Ещё → Загрузки» или «Файлах».' :
      'Следующая часть начинается с №' + first.value + ' из ' + total + '.';
  };
  open.click();

})();
