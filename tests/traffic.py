"""Offline WebKit exercise for PWA, instrumentation, network view and refresh."""
from pathlib import Path
import os, json, threading
from websockets.sync.server import serve
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
def script(name):
    return (root / 'Lens' / 'Tools' / (name + '.js')).read_text()

def echo(ws):
    for message in ws:
        ws.send('echo')

with serve(echo, '127.0.0.1', 0) as server, sync_playwright() as pw:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = 'ws://127.0.0.1:' + str(server.socket.getsockname()[1]) + '/chat' 
    browser = pw.webkit.launch(executable_path=pw.webkit.executable_path, env=dict(os.environ))
    page = browser.new_page()
    page.set_default_timeout(5000)
    page.add_init_script('(() => {const lensTraffic=["streams","calls"];\n' + script('Traffic') + '\n})()')
    page.add_init_script('(() => {const lensPreviewURL="http://127.0.0.1";\n' + script('Standalone') + '\n})()')
    page.add_init_script(script('Observe'))
    page.route('**/*', lambda route: route.fulfill(content_type='text/html', body='<p>local</p>'))
    page.goto('http://127.0.0.1/pwa?key=private')
    assert page.evaluate('navigator.standalone && matchMedia("(display-mode: standalone)").matches')
    page.evaluate("""async url => {
      await fetch('/asset?private', {method:'POST', body:'private'})
      await new Promise(resolve => {
        const xhr = new XMLHttpRequest()
        xhr.open('GET','/xhr?private')
        xhr.onloadend = resolve
        xhr.send()
      })
      navigator.sendBeacon('/beacon?private', 'private')
      const sse = new EventSource('/sse?private')
      sse.close()
      await new Promise((resolve,reject) => {
        const ws = new WebSocket(url+'?private')
        ws.onopen = () => ws.send('private')
        ws.onmessage = () => ws.close()
        ws.onclose = resolve
        ws.onerror = reject
        setTimeout(() => reject(Error('WS timeout')), 3000)
      })
    }""",url)
    capture = 'async(networkOnly)=>{const trafficJSON = __lensTraffic(), traceEnabled=true, quickCode=true;\n' + (root/'Lens/Capture.js').read_text() + '\n}'
    payload = json.loads(page.evaluate(capture, False))
    calls = {r['source']:r for r in payload['traffic']}
    assert 'private' not in json.dumps(payload['traffic'] + payload['resources']), payload
    assert calls['fetch']['method']=='POST' and calls['XHR']['status']==200, calls
    assert calls['beacon']['state']=='queued' and calls['EventSource']['state']=='closed', calls
    assert calls['WebSocket']['url']==url and calls['WebSocket']['incoming']==calls['WebSocket']['outgoing']==1, calls
    assert calls['WebSocket']['state']=='closed', calls
    assert calls['fetch']['from']=='http://127.0.0.1/pwa'
    page.evaluate("async()=>{await fetch('/second')}")
    update = json.loads(page.evaluate(capture, True))
    assert 'html' not in update and len(update['traffic'])==6, update
    ui = browser.new_page(viewport={'width':320,'height':650}, is_mobile=True,has_touch=True)
    ui.set_default_timeout(5000)
    errors = []
    ui.on('pageerror', lambda e: errors.append(str(e)))
    ui.add_init_script('window.saved=[]; window.webkit={messageHandlers:{lens:{postMessage(o){window.saved.push(o)}}}}')
    ui.goto((root/'Lens/Inspector/index.html').as_uri())
    def start(data): ui.evaluate('data=>window.begin(JSON.stringify(data),"network")', data)
    def tap(key): ui.locator('[data-a="' + key + '"]').first.click()
    def fits(): assert ui.evaluate('document.documentElement.scrollWidth <= innerWidth')
    start(payload)
    fits()
    tap('calls')
    tap('netfilter:streams')
    assert ui.locator('.net').count()==2
    tap('group:1')
    fits()
    tap('flow:4')
    assert ui.locator('.net').count()==1
    tap('resource:4')
    assert url in ui.locator('dialog').inner_text()
    assert 'private' not in ui.locator('dialog').inner_text()
    tap('close')
    tap('netexport')
    assert len(json.loads(ui.evaluate('saved[0].body'))['calls'])==1
    tap('refreshNetwork')
    assert ui.evaluate('saved.at(-1).action')=='refreshNetwork'
    ui.evaluate('data=>window.updateNetwork(JSON.stringify(data))', update)
    tap('calls')
    assert ui.locator('.net').count()==6
    ui.fill('#netq','second')
    assert ui.locator('.net').count()==1
    start({'kind':'files','files':[{'name':'capture.csv','text':'Source,Destination,Protocol,Length,Info\n1.2.3.4,10.0.0.1,<img src=x>,300,private'}]})
    assert ui.locator('.net').count()==1
    tap('resource:0')
    assert ui.locator('dialog img').count()==0 and 'private' not in ui.locator('dialog').inner_text()
    assert not errors, errors
    print('HTTP PWA, WebSocket, XHR, fetch, beacon, SSE, routing, refresh, CSV and redaction OK')
    browser.close()
    server.shutdown()
