"""🧩 der → den → dem: 👁 sentence meaning in the app language, hidden until tapped. Run: python3 -m http.server 8799 &  then  python3 tests/case_meaning_app.py"""
import sys
from playwright.sync_api import sync_playwright
BASE="http://localhost:8799/"; bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
CARD="""(a)=>{ const w=VC.byId[a.id]; VC.csLv='dat'; VC.run={ mode:'case', list:[{ id:a.id, type:'case', c:a.c, k:a.k, t:a.t, why:'x', ans:'der', opts:['der','die','das','den','dem'] }], i:0, show:false, pick:null, n:0, ok:0, seen:{} }; go('vocabq'); }"""
with sync_playwright() as p:
    b=p.chromium.launch(executable_path="/usr/bin/google-chrome",args=["--no-sandbox"])
    g=b.new_page(viewport={"width":390,"height":844}); errs=[]; g.on("pageerror",lambda e:errs.append(str(e)))
    g.goto(BASE,wait_until="domcontentloaded"); g.wait_for_function("typeof vcOpen==='function'"); g.evaluate("vcLoadData()"); g.wait_for_function("VC.d")
    g.evaluate("""()=>{ for(const w of [{ id:'hm', w:'die Heimat', g:'die', lv:'B1', tr:{en:'home(land)',es:'la patria'} },{ id:'vt', w:'der Arbeitsvertrag', g:'der', lv:'B1', tr:{en:'employment contract',es:'el contrato de trabajo'} },{ id:'ap', w:'der Apfel', g:'der', lv:'A1', tr:{en:'apple',es:'la manzana'} }]){ VC.d.words.push(w); VC.byId[w.id]=w; } }""")
    def show(ui,a):
        g.evaluate(f"UI='{ui}'"); g.evaluate(CARD,a); g.wait_for_selector(".cssent")
        hidden=not g.locator(".vccard .vcxt div").is_visible(); g.click(".vccard .vcxt summary"); return hidden, g.inner_text(".vccard .vcxt div")
    h,t=show("en",{"id":"hm","c":"dat","k":"def","t":"Ich bin zufrieden mit ___ {N}."}); ok(h,"hidden until tapped"); ok(t=="I'm happy with the home(land).",f"en: {t}")
    h,t=show("es",{"id":"hm","c":"dat","k":"def","t":"Ich bin zufrieden mit ___ {N}."}); ok(t=="Estoy contento/a con la patria.",f"es: {t}")
    h,t=show("es",{"id":"vt","c":"dat","k":"def","t":"Das gehört ___ {N}."}); ok(t=="Eso es del contrato de trabajo.",f"es de+el → del: {t}")
    h,t=show("es",{"id":"vt","c":"nom","k":"def","t":"___ {N} ist neu."}); ok(t=="El contrato de trabajo es nuevo.",f"es capital + nuevo: {t}")
    h,t=show("es",{"id":"hm","c":"nom","k":"def","t":"___ {N} ist neu."}); ok(t=="La patria es nueva.",f"es feminine nueva: {t}")
    h,t=show("en",{"id":"ap","c":"akk","k":"ind","t":"Es gibt ___ {N}."}); ok(t=="There is an apple.",f"en ein → an: {t}")
    h,t=show("es",{"id":"ap","c":"akk","k":"ind","t":"Es gibt ___ {N}."}); ok(t=="Hay una manzana.",f"es ein → una: {t}")
    h,t=show("es",{"id":"hm","c":"akk","k":"def","t":"Kennst du ___ {N}?"}); ok(t=="¿Conoces la patria?",f"es question: {t}")
    h,t=show("uk",{"id":"hm","c":"akk","k":"def","t":"Ich sehe ___ {N}."}); ok(t=="I see the home(land).",f"other languages → English: {t}")
    ok(not errs,f"no errors {errs[:1]}")
    b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
