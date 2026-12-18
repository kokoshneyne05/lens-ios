"""Offline WebKit regression for an explicit, same-origin frame snapshot and ZIP round trip."""
from pathlib import Path
import json
import os
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
with sync_playwright() as pw:
    browser = pw.webkit.launch(executable_path=pw.webkit.executable_path, env=dict(os.environ))
    page = browser.new_page()
    seen = []

    def fixture(route):
        url = route.request.url
        seen.append(url)
        if '/good.js' in url:
            return route.fulfill(content_type='application/javascript', body='window.loaded = true')
        if url.startswith('https://outside.test/'):
            body = '<p>FOREIGN-BODY</p>'
        elif '/child' in url:
            body = """<input value="HIDDEN"><textarea>HIDDEN</textarea><div data-private="HIDDEN"></div>
            <script src="/good.js?token=HIDDEN"></script><canvas id="screen"></canvas>"""
        else:
            body = """<iframe src="/child?key=HIDDEN" allow="autoplay; gamepad"></iframe>
            <iframe src="https://outside.test/"></iframe>"""
        route.fulfill(content_type='text/html', body='<!doctype html>' + body)

    page.route('**/*', fixture)
    page.add_init_script(path=str(root / 'Lens/Tools/Observe.js'))
    page.goto('https://example.test/')
    page.frames[1].evaluate("""() => {
        const e = new Event('securitypolicyviolation');
        Object.assign(e, {disposition:'report',effectiveDirective:'style-src-attr',lineNumber:2});
        window.dispatchEvent(e)
        document.querySelector('canvas').dispatchEvent(new Event('webglcontextlost'))
        window.dispatchEvent(new ErrorEvent('error',{message:'HIDDEN',error:new TypeError('HIDDEN')}))
        const audio = document.createElement('audio')
        document.body.append(audio)
        audio.dispatchEvent(new Event('error'))
    }""")
    capture = 'async([frameAudit, quickCode, networkOnly])=>{ const includeCache=false;\n' + (
        root / 'Lens/Capture.js').read_text() + '\n}'
    before = len(seen)
    normal = json.loads(page.evaluate(capture, [False, False, False]))
    assert normal['frames'] == []
    quick = json.loads(page.evaluate(capture, [True, True, False]))
    assert not quick['extended'] and all('html' not in f for f in quick['frames'])
    raw = page.evaluate(capture, [True, False, False])
    full = json.loads(raw)
    assert 'HIDDEN' not in raw and 'FOREIGN-BODY' not in raw
    frame, outside = full['frames']
    assert frame['canvas'] == 1 and frame['scripts'] == 1 and frame['state'] == 'complete'
    assert frame['allow'] == ['autoplay', 'gamepad']
    assert 'screen' in frame['html'] and outside['state'] == 'unavailable' and 'html' not in outside
    assert any(e.get('frame') == 1 and e.get('disposition') == 'report' for e in full['journal']['events'])
    assert {'webglcontextlost','TypeError','audio · unknown'} <= {
        row['tag'] for row in full['journal']['events'] if row.get('frame') == 1
    }
    assert any(r.get('frame') == 1 and r['url'].endswith('/good.js') for r in full['resources'])
    update = page.evaluate(capture, [True, True, True])
    assert len(seen) == before
    assert all('html' not in f for f in json.loads(update)['frames'])

    ui = browser.new_page(viewport={'width': 390, 'height': 820}, is_mobile=True, has_touch=True)
    ui.set_default_timeout(3700)
    ui.add_init_script("window.saved=[]; window.webkit={messageHandlers:{lens:{postMessage:x=>saved.push(x)}}}")
    errors = []
    ui.on('pageerror', lambda e: errors.append(str(e)))
    ui.goto((root / 'Lens/Inspector/index.html').as_uri())
    blocked = []
    def block(route):
        blocked.append(route.request.resource_type)
        route.abort()
    ui.route('http*://**/*', block)

    def click(name):
        ui.locator('button[data-a="' + name + '"]').first.click()

    ui.evaluate('s=>window.begin(s)', raw)
    assert ui.locator('[data-a=coverage]').count(), (ui.locator('body').inner_text()[:250], errors, blocked)
    click('coverage')
    assert '0 из 1' in ui.locator('dialog').inner_text()
    click('file:1')
    assert 'screen' in ui.locator('#source').inner_text()
    click('page:network')
    ui.evaluate('s=>window.updateNetwork(s)', update)
    click('netfilter:children')
    assert 'good.js' in ui.locator('#netlist').inner_text()
    click('export')
    click('zip')
    zipped = ui.evaluate("saved.find(x=>x.ext==='zip').body")
    payload = {'kind':'files','files':[{'name':'sample.zip','role':'lenszip','text':zipped}]}
    ui.evaluate('s=>window.begin(s)', json.dumps(payload))
    assert ui.locator('[data-a=coverage]').count(), (ui.locator('body').inner_text()[:250], errors, blocked)
    click('coverage')
    assert 'Сохранено документов фреймов · 1' in ui.locator('dialog').inner_text()
    click('file:1')
    assert 'screen' in ui.locator('#source').inner_text()
    assert not errors, errors
    assert not blocked, blocked
    print('Same-origin capture, cross-origin exclusion, redaction, network and ZIP round trip OK')
    browser.close()
