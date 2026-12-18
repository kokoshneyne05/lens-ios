"""Synthetic game timings, local Cache Storage and inspector on a small viewport. No external traffic."""
from pathlib import Path
from playwright.sync_api import sync_playwright
import json, os

root = Path(__file__).resolve().parents[1]
with sync_playwright() as pw:
    browser = pw.webkit.launch(executable_path=pw.webkit.executable_path, env=dict(os.environ))
    page = browser.new_page()
    seen = []
    def fixture(route):
        seen.append(route.request.url)
        body = ('<html><body><canvas></canvas></body></html>' if '/games/' in route.request.url
                else '<html><body><iframe src="/games/demo/"></iframe></body></html>')
        route.fulfill(content_type='text/html', body=body)
    page.route('**/*',fixture)
    page.add_init_script(path=str(root / 'Lens/Tools/Observe.js'))
    page.goto('https://lab.test/')
    page.evaluate("""async()=>{
      const cache = await caches.open('fixture')
      for(let i=0;i<64;i++)
        await cache.put('/games/demo/'+i+'.js?query=HIDDEN',
          new Response('const value='+i,{headers:{'Content-Type':'text/javascript'}}))
    }""")
    for n,frame in enumerate(page.frames):
        frame.evaluate("""child=>{
          const rows=Array.from({length:12004},(_,i)=>({
            name:child?'https://lab.test/games/demo/'+i+'.js?key=HIDDEN':'https://static.test/'+i+'.png',
            initiatorType:child?'script':'img',entryType:'resource',startTime:i+1,duration:1,
            responseEnd:i+2,decodedBodySize:i+2,transferSize:3
          }))
          window.performance.getEntriesByType = name=>name==='resource'?rows:[]
        }""", bool(n))
    capture="async()=>{const includeCache=true,frameAudit=true;\n"+(root/'Lens/Capture.js').read_text()+"\n}"
    raw=page.evaluate(capture)
    data=json.loads(raw)
    assert 'HIDDEN' not in raw
    assert len(data['resources'])==24000 and data['frames'][0]['entries']==12000
    assert data['frames'][0]['limited'] and len(data['cached'])==60
    assert data['cached'][0]['cacheSlot']==1 and data['storage']['caches'][0]['total']==64
    assert len(seen)==2
    log="async(acknowledged)=>{const session='S',documentKey='D',begin=false;\n"+(root/'Lens/Tools/GameLog.js').read_text()+"\n}"
    batch=json.loads(page.evaluate(log,{}))
    assert len(batch['resources'])==24000 and batch['limited']
    assert json.loads(page.evaluate(log,batch['revisions']))['resources']==[]
    ui=browser.new_page(viewport={'width':320,'height':650},is_mobile=True,has_touch=True)
    ui.set_default_timeout(12000)
    ui.add_init_script('window.saved=[]; window.webkit={messageHandlers:{lens:{postMessage(o){window.saved.push(o)}}}}')
    errors=[]
    ui.on('pageerror',lambda e: errors.append(str(e)))
    ui.goto((root/'Lens/Inspector/index.html').as_uri())
    ui.evaluate('s=>window.begin(s)',raw)
    def tap(key):
        ui.locator('button[data-a="'+key+'"]').first.click()
    def fits():
        assert ui.evaluate('document.documentElement.scrollWidth <= innerWidth')
    fits()
    tap('gameNet')
    assert ui.locator('.net').count()==100
    fits()
    tap('netPage:12000')
    assert '11999.js' in ui.locator('#netlist').inner_text()
    tap('servers')
    assert 'lab.test' in ui.locator('#netlist').inner_text() and ui.locator('.net').count()==1
    ui.locator('.net').first.click()
    tap('order:bytes')
    assert '11999.js' in ui.locator('.net').first.inner_text()
    ui.fill('#netq','/demo/0.js')
    assert ui.locator('.net').count()==1
    ui.locator('.net').first.click()
    assert 'Кэш' in ui.locator('dialog').inner_text()
    tap('close')
    tap('live')
    ui.wait_for_timeout(5600)
    assert ui.evaluate("saved.some(s=>s.action==='refreshNetwork')")
    tap('live')
    tap('page:store')
    fits()
    assert ui.locator('main button[data-a^="file:"]').count()==60, (ui.locator('main button').count(),ui.locator('main').inner_text()[:250])
    assert not errors,errors[:1]
    print('WebKit simulated game · 24,000 timings, 60 code files, paging, hosts, live refresh and cache links OK')
    browser.close()
