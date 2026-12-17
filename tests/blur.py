"""Offline DOM fixture only. No account, external requests or actual game data."""
import os, io, json, zipfile
from pathlib import Path
from urllib.parse import urlsplit
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
src = (root/'Lens/Tools/Blur.js').read_text()
show = 'async()=>{\n'+src+"\nreturn !!document.querySelector('[data-lens-ui=blur]');}"
base = 'https://gamecloud.uz'
head = '<meta name="viewport" content="width=device-width, initial-scale=1">'
mode = 'ok'
assets = []
dummy = b'\x00fixture-data\xfe'
manifest = {'id':'local-test', 'files':[['data/fixture.bin',len(dummy)]]}

def stub(route):
    path=urlsplit(route.request.url).path
    if '/assets/' in path:
        assets.append(path)
        if path.endswith('/install-manifest.json'):
            rows = {'files':[['../reject',1]]} if mode=='bad-path' else manifest
            return route.fulfill(content_type='application/json',body=json.dumps(rows))
        if mode=='403':
            return route.fulfill(status=403,body='blocked')
        return route.fulfill(content_type='application/octet-stream',
                             headers={'x-gc-enc':'1'} if mode=='encoded' else {},body=dummy)
    if path=='/home':
        return route.fulfill(content_type='text/html',body=head+'<iframe src="/games/blur/menu.html"></iframe>')
    return route.fulfill(content_type='text/html',body=head+'<p>Local test</p>')

with sync_playwright() as pw:
    browser=pw.webkit.launch(executable_path=pw.webkit.executable_path,env=dict(os.environ))
    ctx=browser.new_context(viewport={'width':320,'height':660},is_mobile=True,has_touch=True,accept_downloads=True)
    ctx.route('**/*',stub)
    page=ctx.new_page()
    page.set_default_timeout(6000)
    errors=[]
    page.on('pageerror',lambda err:errors.append(str(err)))
    page.add_init_script('(()=>{const lensPreviewURL="https://gamecloud.uz/";\n'+(root/'Lens/Tools/Standalone.js').read_text()+'\n})()')
    page.goto('https://other.test/home')
    assert not page.evaluate(show)
    page.goto(base+'/home')
    assert page.evaluate('navigator.standalone')
    assert page.evaluate(show) and page.evaluate(show)
    assert page.locator('#blur-zip-tool').count()==1 and not assets
    assert page.locator('#blur-zip-tool section').evaluate('el=>el.scrollWidth<=el.clientWidth+1')
    page.locator('#build').tap()
    page.locator('#save').wait_for()
    assert len(assets)==2, assets
    assert page.locator('#save').get_attribute('download')=='Blur_0001-0001.zip'
    with page.expect_download() as save:
        page.locator('#save').tap()
    result=save.value
    assert not result.failure(), result.failure()
    with zipfile.ZipFile(io.BytesIO(result.path().read_bytes())) as z:
        assert z.testzip() is None
        assert z.namelist()==['assets/install-manifest.json','assets/data/fixture.bin']
        assert z.read('assets/data/fixture.bin')==dummy
        assert json.loads(z.read('assets/install-manifest.json'))==manifest
    page.evaluate("""document.getElementById('blur-zip-tool').dispatchEvent(
        new CustomEvent('lens-file-ready',{detail:'Blur_0001-0001.zip'}))""")
    assert 'Lens сохранил' in page.locator('#blur-zip-tool p').inner_text()
    page.locator('#next').tap()
    for mode, expected in [('403','403'),('encoded','Нет готового файла'),('bad-path','Недопустимый путь')]:
        assets.clear()
        page.locator('#build').tap()
        page.locator('#blur-zip-tool p').filter(has_text=expected).wait_for()
        assert page.locator('#save').is_hidden()
        assert len(assets)==(1 if mode=='bad-path' else 2),assets
    assert not errors,errors
    print('Blur offline WebKit PWA: iframe, single activation, ZIP download + CRC, app acknowledgement, 403, encryption and path validation OK')
    browser.close()
