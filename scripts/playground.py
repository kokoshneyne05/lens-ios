from pathlib import Path
import shutil
import sys
project=Path(__file__).resolve().parents[1]
tools=project/'Lens/Tools'
out=Path(sys.argv[1])
out.mkdir(exist_ok=True,parents=True)
shutil.copy(project/'examples/playground/index.html',out/'index.html')
for file in ('Modules.js','Workbench.js'):
    shutil.copy(tools/file,out/file)
(out/'standalone-page.js').write_text(""";(() => {
if (new URL(location.href).searchParams.get("preview") !== "1") return
const lensPreviewURL=location.href
"""+(tools/'Standalone.js').read_text()+"\n})();")
