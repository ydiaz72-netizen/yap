"""Flashcards: example sentence meaning, hidden until tapped. Run: python3 -m http.server 8799 &  then  python3 tests/vocab_xt_app.py"""
import sys, os, json
from playwright.sync_api import sync_playwright
BASE=f"http://localhost:{sys.argv[1] if len(sys.argv)>1 else 8799}/"; SHOT=os.environ.get("SHOT"); bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
for lv in ["a1","a2"]:
    w=json.load(open(f"vocab/de-{lv}.json",encoding="utf8"))["words"]
    ok(all(x.get("xt",{}).get("en") and x["xt"].get("es") for x in w),f"{lv}: every example has en + es")
with sync_playwright() as p:
    exe="/usr/bin/google-chrome"; b=p.chromium.launch(args=["--no-sandbox"],**({"executable_path":exe} if os.path.exists(exe) else {}))
    for ui,want in [("es","Primero comer, luego estudiar."),("en","First eat, then study."),("uk","First eat, then study.")]:
        g=b.new_page(viewport={"width":390,"height":844}); errs=[]; g.on("pageerror",lambda e:errs.append(str(e)))
        g.goto(BASE,wait_until="domcontentloaded"); g.wait_for_function("typeof vcOpen==='function'")
        g.evaluate(f"setUI&&setUI('{ui}')") if g.evaluate("typeof setUI==='function'") else g.evaluate(f"UI='{ui}'")
        g.evaluate("vcLoadData()"); g.wait_for_function("VC.d")
        g.evaluate("()=>{ VC.run={ list:[{id:'dann',type:'flip'}], i:0, show:true, pick:null }; go('vocabq'); }")
        ok(g.locator(".vcxt").count()==1 and not g.locator(".vcxt div").is_visible(),f"{ui}: meaning hidden at first")
        if SHOT and ui=="es": g.screenshot(path=f"{SHOT}/x1.png",full_page=True)
        g.click(".vcxt summary"); ok(g.locator(".vcxt div").inner_text()==want,f"{ui}: tap shows '{want}'")
        if SHOT and ui=="es": g.screenshot(path=f"{SHOT}/x2.png",full_page=True)
        ok(not errs,f"{ui}: no errors {errs[:1]}")
    b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
