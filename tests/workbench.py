from pathlib import Path
import os,json
from playwright.sync_api import sync_playwright
base=Path(__file__).resolve().parents[1]
tools=base/'Lens/Tools'
html=(base/'examples/playground/index.html').read_text().replace('<script src="standalone-page.js"></script>','')
# Testing only: expose the closed root to the runner so it can locate real controls.
def fixture(browser,preview=False,origin="https://lab.test",size=390):
    page=browser.new_page(viewport={"width":size,"height":812},has_touch=True,is_mobile=True)
    page.set_default_timeout(3700)
    page.on("pageerror",lambda e: errors.append(str(e)))
    page.add_init_script("""const attach=Element.prototype.attachShadow
    Element.prototype.attachShadow=function(o){return attach.call(this,{mode:'open'})}""")
    page.add_init_script(path=str(tools/'Observe.js'))
    if preview:
        page.add_init_script("(()=>{const lensPreviewURL='https://lab.test/';\n"+(tools/'Standalone.js').read_text()+"\n})()")
    def response(route):
        path=route.request.url.split('/')[-1]
        if path in ['Modules.js','Workbench.js']:
            route.fulfill(content_type='application/javascript',body=(tools/path).read_text())
        else:
            route.fulfill(content_type='text/html',body=html)
    page.route("**/*",response)
    page.goto(origin+"/")
    page.wait_for_timeout(120)
    return page
def shot(name):
    if os.getenv("CAPTURES"):p.screenshot(path=os.getenv("CAPTURES")+"/"+name+".png")
with sync_playwright() as pw:
    browser=pw.webkit.launch(executable_path=pw.webkit.executable_path,env=dict(os.environ))
    errors=[]
    p=fixture(browser)
    assert p.locator('#mediaValue').inner_text()=='false'
    shot('live')
    def press(label):
        p.locator('[data-lens-ui=editor]').get_by_role('button',name=label,exact=True).first.tap()
    def choose(selector):
        p.locator('#edit').tap()
        r=p.locator(selector).bounding_box()
        p.touchscreen.tap(r['x']+8,r['y']+12)
        p.wait_for_selector('[data-lens-ui=editor] .box')
    choose('h1')
    shot('pick')
    for width in [320,390,520,768,390]:
        p.set_viewport_size({'width':width,'height':812})
        assert p.locator('.box .tabs button').count()==6
        assert p.locator('.box .tabs').evaluate('el => el.scrollWidth <= el.clientWidth && [...el.children].every(b=>b.scrollWidth <= b.clientWidth)')
    assert '<h1>' in p.locator('.box pre').inner_text()
    press('Текст')
    p.locator('.box textarea').fill('Новый заголовок')
    press('Применить текст')
    assert p.locator('h1').inner_text()=='Новый заголовок'
    press('CSS')
    p.locator('.box input').fill('red')
    press('Применить CSS')
    assert p.locator('h1').evaluate("(el)=>getComputedStyle(el).color")=='rgb(255, 0, 0)'
    press('Правила CSS')
    assert 'color: red' in p.locator('.box pre').first.inner_text()
    assert p.locator('.box pre').count()>1
    press('Атрибуты')
    p.locator('.box input').fill('sample-title')
    press('Применить')
    assert p.locator('h1').get_attribute('class')=='sample-title'
    press('Скрыть')
    assert not p.locator("h1").is_visible()
    press('↶ 4')
    assert p.locator('h1').is_visible()
    press('Удалить')
    assert p.locator("h1").count()==0
    press('↶ 4')
    press('↷ 1')
    assert p.locator("h1").count()==0
    press('↶ 4')
    press('Дерево')
    p.locator('.box input').fill('#check')
    press('Найти')
    p.locator('.box .item').first.tap()
    assert p.locator('.box .chip').inner_text()=='section#check'
    src=(base/'Lens/Capture.js').read_text()
    report=json.loads(p.evaluate("async()=>{const includeCache=false,quickCode=true;\n"+src+"\n}"))
    assert 'Новый заголовок' in report['html'] and 'data-lens-ui="editor"' not in report['html']
    press('✕')
    p.locator('#modules button').first.tap()
    assert p.locator('h1').evaluate("e=>getComputedStyle(e).outlineStyle")=='solid'
    p.reload()
    assert p.locator('#modules button').first.get_attribute('aria-pressed')=='true'
    p.locator('#reset').click()
    assert p.locator('h1').evaluate("e=>getComputedStyle(e).outlineStyle")=='none'
    p.close()
    for origin in ['https://lab.test','https://other.test']:
        p=fixture(browser, True,origin,320)
        state=json.loads(p.evaluate('()=>{'+(tools/'Status.js').read_text()+'}'))
        enabled=origin=='https://lab.test'
        print(origin,state)
        assert state['standalone']==state['media']==enabled
        assert p.locator('#stand').is_visible()==enabled
        assert p.locator('#normal').is_visible()!=enabled
        assert p.locator('#mediaValue').inner_text()==str(enabled).lower()
        assert p.evaluate("window.matchMedia('(min-width: 100px)').matches")
        if enabled:shot('pwa')
        p.close()
    print('Errors',errors)
    assert not errors
    print("WebKit passed • touch selection, DOM, undo/redo, style, text, modules, status and display mode")
    browser.close()
