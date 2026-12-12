"""🧩 der → den → dem: 💡 Hint shows the article table, then which case. Run: python3 -m http.server 8799 &  then  python3 tests/case_hint_app.py"""
import sys, os
from playwright.sync_api import sync_playwright
BASE="http://localhost:8799/"; bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
with sync_playwright() as p:
    b=p.chromium.launch(executable_path="/usr/bin/google-chrome",args=["--no-sandbox"])
    g=b.new_page(viewport={"width":390,"height":844}); errs=[]; g.on("pageerror",lambda e:errs.append(str(e)))
    g.goto(BASE,wait_until="domcontentloaded"); g.wait_for_function("typeof vcOpen==='function'"); g.evaluate("UI='en'"); g.evaluate("vcLoadData()"); g.wait_for_function("VC.d")
    g.evaluate("""()=>{ const w={ id:'km', w:'die Kaltmiete', g:'die', lv:'B1', tr:{en:'rent without utilities'} }; VC.d.words.push(w); VC.byId.km=w;
      VC.csLv='dat'; VC.run={ mode:'case', list:[{ id:'km', type:'case', c:'akk', k:'def', t:'Ich sehe ___ {N}.', why:'sehen', ans:'die', opts:['der','die','das','den','dem'] }], i:0, show:false, pick:null, n:0, ok:0, seen:{} }; go('vocabq'); }""")
    g.wait_for_selector(".cssent")
    ok("Dativ round (mixed)" in g.inner_text(".vccard .ecmeta"),"label says Dativ round (mixed), not Dativ")
    ok(g.locator(".cshint").count()==0 and g.locator("button:has-text('Hint: show the table')").count()==1,"hint button, table hidden")
    g.click("button:has-text('Hint: show the table')")
    t=g.text_content(".cshint")
    ok("Nom" in t and "Akk" in t and "Dat" in t and "den" in t and "dem" in t,"table: Nom / Akk / Dat")
    ok("die 👈" in t,"noun's gender row marked (die)")
    ok("Akkusativ" not in t,"case not given away yet")
    g.click("button:has-text('Which case is it?')")
    ok("sehen → Akkusativ" in g.inner_text(".cshint"),"second tap: sehen → Akkusativ")
    g.click(".csopts button:has-text('die')")
    ok(g.locator(".cshint").count()==0 and "Richtig" in g.inner_text("body"),"after answering the hint closes, answer counts")
    g.evaluate("""()=>{ VC.run.list.push({ id:'km', type:'case', c:'dat', k:'ind', t:'Was machst du mit ___ {N}?', why:'mit', ans:'einer', opts:['ein','eine','einen','einem','einer'] }); vcNext(); }""")
    ok(g.locator(".cshint").count()==0,"next card: hint closed again")
    g.click("button:has-text('Hint: show the table')")
    ok("einer" in g.inner_text(".cshint") and "Plural" not in g.inner_text(".cshint"),"ein-words card shows the ein table")
    g.evaluate("VC.csLv='akk'; xr()"); ok("round" not in g.inner_text(".vccard .ecmeta"),"Akkusativ round label unchanged")
    ok(not errs,f"no errors {errs[:1]}")
    b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
