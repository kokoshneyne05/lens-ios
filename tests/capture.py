from playwright.sync_api import sync_playwright
from pathlib import Path
import json,os
root=Path(__file__).resolve().parents[1]
with sync_playwright() as pw:
    browser=pw.webkit.launch(executable_path=pw.webkit.executable_path,env=dict(os.environ))
    page=browser.new_page()
    page.add_init_script(path=str(root/'Lens/Tools/Observe.js'))
    seen=[]
    def fulfill(route):
        seen.append(route.request.url)
        if 'asset.js' in route.request.url:
            return route.fulfill(content_type="text/javascript",body="console.log('hello')")
        route.fulfill(content_type="text/html",body="""<html><body>
        <input value="private-value"><textarea>private-value</textarea>
        <script src="/asset.js?key=private-value"></script></body></html>""")
    page.route("**/*",fulfill)
    page.goto("https://lab.test/")
    page.evaluate("""async()=>{
      await new Promise((resolve,reject)=>{
        const req=indexedDB.open('notes',1)
        req.onupgradeneeded=()=>{
          const store=req.result.createObjectStore('docs')
          store.createIndex('byName','name')
          store.put('private-record','id')
        }
        req.onerror=reject
        req.onsuccess=()=>{req.result.close();resolve()}
      })
      const transient=document.createElement('script')
      transient.type='application/json'
      transient.textContent='{"private":"not-for-journal"}'
      document.body.append(transient)
      transient.remove()
      const cache=await caches.open('site-v1')
      await cache.put('/asset.js?private=1',new Response('/*cached*/',{headers:{'Content-Type':'text/javascript'}}))
      await cache.put('/private.json',new Response('private-record',{headers:{'Content-Type':'application/json'}}))
    }""")
    capture="async(includeCache)=>{\n"+(root/'Lens/Capture.js').read_text()+"\n}"
    initial=len(seen)
    data=json.loads(page.evaluate(capture,False))
    assert data['cached']==[]
    log=data['journal']['events']
    assert any(e['kind']=='remove' and e['tag']=='script' and e['length']>0 for e in log),log
    assert 'not-for-journal' not in json.dumps(log) and 'private-value' not in json.dumps(log)
    assert data['storage']['databases'][0]['schema']==[{'name':'docs','count':1,'autoIncrement':False,'indices':['byName']}], data['storage']
    assert 'value="private-value"' not in data['html'] and '>private-value<' not in data['html']
    assert 'private-value' not in json.dumps(data['resources'])
    assert "private-record" not in json.dumps(data)
    assert data['storage']['databases'][0]['stores']==['docs'],data['storage']
    data=json.loads(page.evaluate(capture,True))
    assert data['cached']==[{'url':'https://lab.test/asset.js','text':'/*cached*/','name':'asset.js','role':'cache'}],data
    assert len(seen)==initial,seen
    print('Snapshot, opt-in cache, IndexedDB metadata and redaction OK')
    browser.close()
