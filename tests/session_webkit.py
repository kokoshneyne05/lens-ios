"""Offline local WebKit integration check. Tests a fixture and no remote website."""
from pathlib import Path
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import os,json,threading,tempfile
from playwright.sync_api import sync_playwright

tools=Path(__file__).resolve().parents[1]/'Lens/Tools'
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        data = b'''<!doctype html><meta name="viewport" content="width=device-width">
        <style>@media(display-mode:standalone){p{color:red}}</style><p>demo</p>
        <canvas></canvas><script>
        const c = document.querySelector("canvas").getContext("2d");
        c.fillStyle="red";c.fillRect(0,0,10,10);
        window.ready = c.getImageData(0,0,1,1).data[0]===255;
        </script>'''
        self.send_response(200)
        self.send_header('Content-Type','text/html')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def log_message(self,*args): pass

def database(page,write):
    return page.evaluate("""write=>new Promise((resolve,reject)=>{
    const req=indexedDB.open('sample',1)
    req.onupgradeneeded=()=>req.result.createObjectStore('items')
    req.onerror=()=>reject(req.error)
    req.onsuccess=()=>{
        const db=req.result
        const tx=db.transaction('items',write?'readwrite':'readonly')
        const store=tx.objectStore('items')
        if(write)store.put(27,'marker')
        const answer=store.get('marker')
        tx.oncomplete=()=>{db.close();resolve(answer.result)}
    }
    })""",write)

with tempfile.TemporaryDirectory() as profile, ThreadingHTTPServer(('127.0.0.1',0),Handler) as server,sync_playwright() as pw:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    url='http://127.0.0.1:'+str(server.server_port)
    def context():
        return pw.webkit.launch_persistent_context(profile,executable_path=pw.webkit.executable_path,env=dict(os.environ),
          viewport={'width':390,'height':750},is_mobile=True,has_touch=True)
    ctx=context()
    page=ctx.new_page()
    page.goto(url)
    assert page.evaluate('ready')
    page.evaluate("""()=>{localStorage.setItem('test','persist');document.cookie='fixture=present; Max-Age=86400; Path=/; SameSite=Lax'}""")
    assert database(page,True)==27
    page.close()
    for profile_name in ['standard','light','clean']:
        page=ctx.new_page()
        if profile_name!='clean':
            page.add_init_script('(()=>{const lensPreviewURL='+json.dumps(url)+',lensLight='+str(profile_name=='light').lower()+',lensAllSites=false;\n'+(tools/'Standalone.js').read_text()+'\n})()')
        if profile_name=='standard': page.add_init_script(path=str(tools/'Observe.js'))
        page.goto(url+'/play')
        assert page.evaluate('ready')
        assert page.evaluate("matchMedia('(display-mode:standalone)').matches")==(profile_name!='clean')
        assert (page.locator('p').evaluate("e=>getComputedStyle(e).color")=='rgb(255, 0, 0)')==(profile_name=='standard')
        assert page.evaluate("localStorage.test")=="persist"
        assert database(page,False)==27
        assert 'fixture=present' in page.evaluate("document.cookie")
        metrics=json.loads(page.evaluate('async()=>{const requestPersistence=false;\n'+(tools/'Storage.js').read_text()+'\n}'))
        if page.evaluate("typeof navigator.storage?.estimate==='function'"):
            assert metrics.get('quota',0)>0
        else:
            assert 'quota' not in metrics
            print('StorageManager unavailable, fallback OK. Testing numeric output with a local stub.')
        stub="const navigator={storage:{estimate:async()=>({usage:450,quota:1073741824}),persisted:async()=>false,persist:async()=>true}};"
        sample=json.loads(page.evaluate('async()=>{const requestPersistence=true;'+stub+(tools/'Storage.js').read_text()+'\n}'))
        assert sample=={'usage':450,'quota':1073741824,'persistent':False,'granted':True}
        info=json.loads(page.evaluate('async()=>{'+(tools/'Health.js').read_text()+'}'))
        assert info['canvases']==1 and info['ready']=='complete' and info['journal']==(profile_name=='standard')
        print(profile_name,'Canvas, metrics and storage OK')
        page.close()
    ctx.close()
    ctx=context()
    page=ctx.new_page()
    page.goto(url)
    assert page.evaluate("localStorage.test")=="persist"
    assert database(page,False)==27
    assert 'fixture=present' in page.evaluate("document.cookie")
    print("WebKit persistent profile retained IndexedDB, localStorage and persistent cookie after process restart")
    ctx.close()
    server.shutdown()
