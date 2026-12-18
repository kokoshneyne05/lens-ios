"""Offline WebKit integration. No remote hosts are contacted."""
import base64, json, os
from pathlib import Path
from playwright.sync_api import sync_playwright
root = Path(__file__).resolve().parents[1]
script = 'async ([action,session,selection])=>{\n' + (root/'Lens/Tools/SiteAssets.js').read_text() + '\n}'
with sync_playwright() as pw:
    browser = pw.webkit.launch_persistent_context('',executable_path=pw.webkit.executable_path,env=dict(os.environ))
    page = browser.new_page()
    seen = []
    def fixture(route):
        seen.append(route.request.url)
        route.fulfill(content_type='text/html',body='<html>Offline test</html>')
    page.route('**/*',fixture)
    page.goto('https://lab.test/')
    page.evaluate("""async()=>{
      const c=await caches.open('offline')
      const data=Uint8Array.from({length:2200003},(_,i)=>i%251)
      const add=(name,body,headers={})=>c.put('/games/demo/'+name,new Response(body,{headers}))
      await add('assets/level.data?sig=SECRET',data)
      await add('assets/a.wasm',new Uint8Array([0,97,115,109]))
      await add('empty.mem',new Uint8Array(0))
      await add('a.js','SECRET',{'cache-control':'private'})
      await add('api/user.json','SECRET')
      await add('session/token.bin','SECRET')
      await add('x.bin','SECRET',{'content-type':'text/html'})
      await c.put('https://other.test/x.js',new Response('SECRET'))
      await c.put('/games/other/b.pak',new Response('second'))
      const db=await new Promise((ok,no)=>{
        const req=indexedDB.open('offline',1)
        req.onupgradeneeded=()=>req.result.createObjectStore('FILES')
        req.onerror=()=>no(req.error)
        req.onsuccess=()=>ok(req.result)
      })
      const t=db.transaction('FILES','readwrite')
      const s=t.objectStore('FILES')
      s.put({contents:new Uint8Array([1,4,9]),ignore:'SECRET'},'/assets/a.pak')
      s.put(new Blob([data]),'/assets/b.data')
      s.put('SECRET','meta.bin')
      s.put(new Uint8Array([0]),'credentials.bin')
      for(let i=0;i<165;i++) s.put('SECRET','skip'+i)
      s.put(data.buffer,'z.bin')
      await new Promise((ok,no)=>{t.oncomplete=ok;t.onerror=()=>no(t.error)})
      db.close()
    }""")
    def call(action,selection=0):
        v=page.evaluate(script,[action,'one',selection])
        assert 'SECRET' not in v and 'sig=' not in v
        return json.loads(v)
    def read(kind,name):
        sources=call('list')
        print(sources)
        group=next(g for g in sources['groups'] if g['kind']==kind and name in g['title'])
        call('start',group['id'])
        files={}
        current=None
        for i in range(100):
            batch=call('read')
            count=0
            for part in batch['chunks']:
                if 'path' in part:
                    assert current is None
                    current=part['path']
                    files[current]=bytearray()
                assert current
                if 'data' in part:
                    data=base64.b64decode(part['data'],validate=True)
                    count+=len(data)
                    files[current].extend(data)
                if part.get('end'):
                    current=None
            assert count<=384*1024
            if batch['done']:
                assert current is None
                call('close')
                return files,batch['skipped']
        raise AssertionError('read did not terminate')
    large=bytes(range(251))*(2200003//251)+bytes(range(2200003%251))
    data,skips=read('cache','demo')
    assert data=={'assets/level.data':large,'assets/a.wasm':b'\0asm','empty.mem':b''},list(data)
    assert skips==2,skips
    data,skips=read('db','FILES')
    assert data=={'assets/a.pak':bytes([1,4,9]),'assets/b.data':large,'z.bin':large},list(data)
    assert skips==167,skips
    assert seen==['https://lab.test/'],seen
    assert page.evaluate('async()=> (await (await caches.open("offline")).keys()).length')==9
    browser.close()
    print('Cache/IDB binary transfer, filtering, paging, byte accuracy and no network OK')
