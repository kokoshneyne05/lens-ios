"""Simulate a PWA, popup and file delivery with local WebKit fixtures only."""
import os, json, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from playwright.sync_api import sync_playwright
from urllib.parse import urlsplit

root = Path(__file__).resolve().parents[1]
tools = root / 'Lens/Tools'
payload = b'\x00fixture\x01'
sites = set()

def reply(route):
    u = urlsplit(route.request.url)
    sites.add(u.hostname)
    if u.path == '/dialog':
        return route.fulfill(content_type='text/html', body="""<meta name="viewport" content="width=device-width, initial-scale=1"><style>button,a{display:block;padding:18px}</style><button id="accept"
            onclick="opener.postMessage('complete', 'https://site.test');window.close()">Return</button>""")
    if u.path == '/asset':
        return route.fulfill(content_type='application/octet-stream',
                             headers={'Access-Control-Allow-Origin': '*', 'Timing-Allow-Origin':'*'}, body=payload)
    return route.fulfill(content_type='text/html', body="""<meta name="viewport" content="width=device-width, initial-scale=1"><style>button,a{display:block;padding:18px}</style><a id="telegram" href="tg://resolve?domain=ExampleBot&start=local">Open</a>
      <button id="popup" onclick="window.open('https://login.test/dialog','_blank')">Popup</button>
      <a id="other" href="https://games.test/play">Play</a>
      <a id="save" download href="/save?signature=hidden">Download</a>
      <script>
      window.completed=false; addEventListener('message', e => {
        if(e.origin==='https://login.test' && e.data==='complete') window.completed=true;
      })
      </script>""")

class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        if self.path.startswith('/save'):
            self.send_header('Content-Type','application/octet-stream')
            self.send_header('Content-Disposition','attachment; filename="bundle.dat"')
            body=payload
        else:
            self.send_header('Content-Type','text/html')
            body=b'<meta name="viewport" content="width=device-width, initial-scale=1"><a id="save" download href="/save?signature=hidden">Download file</a>'
        self.send_header('Content-Length',str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass

with sync_playwright() as pw:
    browser = pw.webkit.launch(executable_path=pw.webkit.executable_path, env=dict(os.environ))
    ctx = browser.new_context(**pw.devices['iPhone 14'], locale="ru-RU", accept_downloads=True)
    ctx.route('**/*', reply)
    page = ctx.new_page()
    page.set_default_timeout(6000)
    page.add_init_script('(()=>{const lensAllSites=true;const lensPreviewURL="https://site.test/";\n'+
                         (tools/'Standalone.js').read_text()+'\n})()')
    page.add_init_script(path=str(tools/'Observe.js'))
    page.goto('https://site.test/')
    assert page.evaluate('navigator.standalone')
    assert page.locator('#telegram').get_attribute('href').startswith('tg://resolve')
    with page.expect_popup() as popup:
        page.locator('#popup').tap()
    popup.value.locator('#accept').tap()
    page.wait_for_function('window.completed')
    assert page.url=='https://site.test/'
    page.locator('#other').tap()
    page.wait_for_url('https://games.test/play')
    assert page.evaluate('navigator.standalone && matchMedia("(display-mode:standalone)").matches')
    log = 'async ([session,begin])=>{const documentKey="fixture";\n'+(tools/'GameLog.js').read_text()+'\n}'
    page.evaluate("async()=>{await (await fetch('/asset?before=hidden')).arrayBuffer()}")
    assert page.evaluate(log,['one',True])
    page.wait_for_timeout(60)
    page.evaluate("async()=>{await (await fetch('https://cdn.test/asset?sig=hidden')).arrayBuffer()}")
    page.wait_for_timeout(150)
    result = json.loads(page.evaluate(log,['one',False]))
    assert len(result['resources'])==1,result
    row=result['resources'][0]
    assert row['source']=='fetch' and row['url']=='https://cdn.test/asset' and row['page']=='https://games.test/play'
    assert 'hidden' not in json.dumps(result)
    assert json.loads(page.evaluate(log,['one',False]))['resources'][0]['id']==row['id']
    page.evaluate('''async () => {
        const frame=document.createElement('iframe')
        frame.src='/frame?key=hidden'
        await new Promise(resolve=>{frame.onload=resolve;document.body.appendChild(frame)})
        await (await frame.contentWindow.fetch('/asset?token=hidden')).arrayBuffer()
    }''')
    page.wait_for_timeout(120)
    children=json.loads(page.evaluate(log,['one',False]))
    assert any(r['page']=='https://games.test/frame' and r['source']=='fetch' for r in children['resources']),children
    assert 'hidden' not in json.dumps(children)
    page.evaluate(log,['two',True])
    assert not json.loads(page.evaluate(log,['two',False]))['resources']
    with ThreadingHTTPServer(('127.0.0.1',0),Fixture) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        download_page=browser.new_page(**pw.devices['iPhone 14'], accept_downloads=True)
        download_page.goto(f'http://127.0.0.1:{server.server_port}/')
        with download_page.expect_download(timeout=6000) as save:
            download_page.locator('#save').tap()
        f=save.value
        assert f.failure() is None, f.failure()
        assert f.suggested_filename=='bundle.dat' and f.path().read_bytes()==payload, f.suggested_filename
        server.shutdown()
    assert sites <= {'site.test','login.test','games.test','cdn.test'}
    print('Local WebKit popup, postMessage, PWA across origins, resource scoping and attachment OK')
    browser.close()
