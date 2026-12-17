from playwright.sync_api import sync_playwright,expect
from pathlib import Path
import os,json,io,base64,zipfile
root=Path(__file__).resolve().parents[1]
with sync_playwright() as pw:
    browser=pw.webkit.launch(executable_path=pw.webkit.executable_path,env=dict(os.environ))
    page=browser.new_page(viewport={"width":390,"height":736},is_mobile=True,has_touch=True)
    errors=[]
    page.on('pageerror',lambda e: errors.append(str(e)))
    page.on('console',lambda msg: print(msg.text[:240]) if msg.type=='error' else None)
    page.set_default_timeout(4000)
    page.goto((root/'Lens/Inspector/index.html').as_uri())
    page.wait_for_timeout(800)
    print(page.locator("body").inner_text()[:360],errors)
    def tap(key):page.locator('[data-a="'+key+'"]').first.click()
    def shot(name):
        if os.getenv("CAPTURES"):page.screenshot(path=os.getenv("CAPTURES")+"/"+name+".png")
    shot("overview")
    for w in [390,320,430,768]:
        page.set_viewport_size({"width":w,"height":736})
        for tab in ["overview","code","network","store","env","decode"]:
            tap("page:"+tab)
            assert page.evaluate('document.documentElement.scrollWidth <= innerWidth'),(tab,w)
            if tab == 'network':
                assert page.locator('.netfilters button, .tabs button').evaluate_all("bs=>bs.every(b=>b.scrollWidth <= b.clientWidth+1)"),w
            if w==390:shot(tab)
    tap('page:overview')
    tap('journal')
    assert page.locator('#netlist article').count()==6
    page.fill('#netq','promo')
    assert page.locator('#netlist article').count()==3
    shot('journal')
    tap('entries')
    tap('page:overview')
    tap('fragments')
    assert 'Hello, Lens!' in page.locator('dialog').inner_text()
    tap('close')
    tap('detail:0')
    page.locator('dialog .primary').click()
    assert "eval" in page.locator('.line.sel').inner_text()
    tap('pretty')
    page.wait_for_selector('button[data-a=pretty].active')
    tap('dom')
    tap('node:3')
    tap('page:network')
    page.fill('#netq','bundle')
    assert page.locator('.net').count()==1
    tap('resource:2')
    tap('close')
    tap('page:env')
    assert 'Домой · true' in page.locator('#comparison').inner_text()
    page.select_option('#device','iPad')
    assert 'Домой · false' in page.locator('#comparison').inner_text()
    page.select_option('#device','iPhone')
    assert page.locator('#checks .yes').count()==3
    page.locator('input[data-env=standalone]').check()
    assert page.locator('#checks .yes').count()==5
    tap('page:decode')
    page.fill('#encoded','SGVsbG8sIExlbnMh')
    tap('decode')
    expect(page.locator("textarea[readonly]")).to_have_value("Hello, Lens!")
    tap('addDecoded')
    page.wait_for_selector('#files')
    tap('markers')
    page.fill('#markers','Hello')
    tap('apply')
    page.wait_for_selector('text=Ваш маркер')
    # Imported text must remain inert in every view.
    requests=[]
    page.on('request',lambda r:requests.append(r.url) if r.url.startswith("https:") else None)
    page.evaluate("d=>window.begin(JSON.stringify(d))", {"kind":"files","files":[
        {"name":'x"><img src=x>.html',"text":'<script>window.pwned=1</script><img src="https://invalid.test/x" onerror="window.pwned=1"><input value="x">' },
        {"name":"db.json","text":'{"name":"SGVsbG8="}'}]})
    tap('page:code')
    tap('dom')
    tap('page:store')
    tap('json:1')
    tap('value:0')
    tap('decode')
    expect(page.locator("textarea[readonly]")).to_have_value("Hello")
    assert not page.evaluate('!!window.pwned') and not requests and not errors,(requests,errors)
    print('WebKit layout, interactions, and isolation OK')
    tap('page:overview')
    with page.expect_file_chooser() as picker:
        tap('import')
    picker.value.set_files({'name':'test.user.js','mimeType':'text/javascript','buffer':b'// ==UserScript==\n// @grant none\n// @require https://invalid.test/nonexistent.js\n// ==/UserScript==\nwindow.pwned=1;'})
    tap('permissions')
    assert '@require' in page.locator('dialog').inner_text()
    assert not page.evaluate('!!window.pwned') and not requests and not errors
    # Exercise the local inspector protocol using a stand-in for the native iOS share bridge.
    page.add_init_script('window.saved=[]; window.webkit={messageHandlers:{lens:{postMessage(o){window.saved.push(o)}}}}')
    page.reload()
    page.evaluate('d=>window.begin(JSON.stringify(d))',{"kind":"files","files":[{"name":"../../demo.js","text":"const a=1;","url":"https://lab.test/demo.js?q=secret"}]})
    tap('export')
    tap('zip')
    msg=page.evaluate('window.saved[0]')
    assert msg['ext']=='zip'
    with zipfile.ZipFile(io.BytesIO(base64.b64decode(msg['body']))) as f:
        names=f.namelist()
        assert len(names)==2 and not any('..' in name.split('/') for name in names)
        assert f.read(names[1])==b'const a=1;'
        assert b'q=secret' not in f.read('report.json')
    tap('page:network')
    tap('resource:0')
    tap('request:0')
    assert page.evaluate('window.saved[1]')=={'action':'request','url':'https://lab.test/demo.js'}
    page.evaluate('d=>window.appendFile(JSON.stringify(d))',{'name':'app.js','text':'/*response*/','role':'source'})
    assert 'response' in page.locator('#source').inner_text()
    assert not errors,errors
    print('ZIP export, native message format and independent GET result OK')
    tap('page:env')
    page.select_option('#device','iPad')
    tap('markers')
    page.fill('#markers','example')
    page.check('#keep')
    tap('apply')
    page.wait_for_selector('dialog',state='hidden')
    config=page.evaluate('window.saved.at(-1)')
    assert config['action']=='preferences'
    assert json.loads(config['body'])['markers']==['example']
    files={'kind':'files','files':[{'name':'До.html','text':'<p>Before</p>\n<main>old</main>'},
        {'name':'После.html','text':'<p>Before</p>\n<main>new <img onerror=window.pwned=1 src="https://invalid.test/x"></main>'}]}
    page.evaluate('d=>window.begin(JSON.stringify(d[0]),"compare",d[1])',[files,config['body']])
    assert page.locator('dialog .result.added').count()==1
    assert 'old' in page.locator('dialog .result.removed').inner_text()
    assert page.locator('dialog img').count()==0
    page.locator('dialog .result.added').tap()
    assert 'new' in page.locator('.line.sel').inner_text()
    tap('global')
    page.fill('#query','Before')
    page.locator('dialog form button').tap()
    expect(page.locator('dialog .result')).to_have_count(2)
    page.locator('dialog .result').first.tap()
    assert page.locator('#source mark').inner_text()=='Before'
    assert page.locator('#files').input_value()=='0'
    tap('page:env')
    assert page.locator('#device').input_value()=='iPad'
    tap('markers')
    assert page.locator('#markers').input_value()=='example' and page.locator('#keep').is_checked()
    assert not page.evaluate('!!window.pwned') and not requests and not errors,(requests,errors)
    print('Diff, literal search, safe markup, preferences bridge and marker restoration OK')
    browser.close()
