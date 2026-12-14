"""Flashcards: 🖼️ Describing pictures (A2) words from the Bildbeschreibung homework. Run: python3 -m http.server 8799 &  then  python3 tests/bild_words_app.py"""
import sys, json
from playwright.sync_api import sync_playwright
BASE="http://localhost:8799/"; bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
d=json.load(open("vocab/de-a2.json",encoding="utf8")); B=[w for w in d["words"] if w["t"]=="bild"]
ok(len(B)>=40,f"{len(B)} words in the new topic")
ok(all(all(w["tr"].get(l) for l in ["en","es","ar","fa","tr","uk","ur"]) and w["xt"]["en"] and w["xt"]["es"] and w["ex"] for w in B),"every word: 7 meanings, sentence, en + es meaning")
ids=[w["id"] for l in ["a1","a2","b1","b2","c1"] for w in json.load(open(f"vocab/de-{l}.json",encoding="utf8"))["words"]]
ok(len(ids)==len(set(ids)),"no duplicate ids in all levels")
ok(all(p[0] in w["ex"] for w in B for p in w["px"]),"sentence parts match the sentence")
with sync_playwright() as p:
    b=p.chromium.launch(executable_path="/usr/bin/google-chrome",args=["--no-sandbox"])
    g=b.new_page(viewport={"width":390,"height":844}); errs=[]; g.on("pageerror",lambda e:errs.append(str(e)))
    g.goto(BASE,wait_until="domcontentloaded"); g.wait_for_function("typeof vcOpen==='function'"); g.evaluate("UI='es'"); g.evaluate("vcLoadData()"); g.wait_for_function("VC.d")
    ok(g.evaluate("!!VC.d.themes.bild && VC.byId['die-zahnbuerste'] && VC.byId['die-zahnbuerste'].g==='die'"),"topic + word loaded")
    g.evaluate("VC.level='A2'; go('vocab')"); g.wait_for_timeout(400)
    ok(g.locator(".vcth button:has-text('Describir imágenes')").count()==1,"topic button in Spanish")
    g.click(".vcth button:has-text('Describir imágenes')"); g.wait_for_timeout(400)
    ok(g.evaluate("VC.run && VC.run.list.every(c=>VC.byId[c.id].t==='bild')"),"session uses only the new words")
    g.evaluate("()=>{ VC.run={ list:[{id:'der-hintergrund',type:'flip'}], i:0, show:true, pick:null }; go('vocabq'); }"); g.wait_for_selector(".vcxt")
    g.evaluate("document.querySelectorAll('.sheet-bg').forEach(x=>x.remove())"); g.click(".vcxt summary"); ok(g.inner_text(".vcxt div")=="Al fondo veo un bosque.","example meaning in Spanish")
    ok(not errs,f"no errors {errs[:1]}")
    b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
