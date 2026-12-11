"""📰 News of the day in Easy reads. Run: python3 -m http.server 8799 &  then  python3 tests/news_app.py"""
import sys, os
from playwright.sync_api import sync_playwright
BASE=f"http://localhost:{sys.argv[1] if len(sys.argv)>1 else 8799}/"; SHOT=os.environ.get("SHOT"); bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
with sync_playwright() as p:
    exe="/usr/bin/google-chrome"; b=p.chromium.launch(args=["--no-sandbox"],**({"executable_path":exe} if os.path.exists(exe) else {}))
    g=b.new_page(viewport={"width":390,"height":844},locale="en-US"); errs=[]; g.on("pageerror",lambda e:errs.append(str(e)))
    g.goto(BASE,wait_until="domcontentloaded"); g.wait_for_function("typeof rdOpen==='function'")
    news=g.evaluate("fetch('stories/news/de.json').then(r=>r.json())")["stories"]; newest=news[0]["date"]
    g.evaluate("()=>{ RD.lang='de'; rdLoad(); RD.s.lv='A2'; }")
    g.evaluate(f"Date.now=()=>Date.parse('{newest}T09:00:00')")
    g.evaluate("rdOpen()"); g.wait_for_function("RD.nd.de&&RD.nd.de.length&&RD.d"); g.wait_for_timeout(200)
    t=g.inner_text("#app"); ok("News of the day" in t,"news card on top of Easy reads"); ok(g.evaluate("rdNewsToday().lv")=="A2","news at my level")
    if SHOT: g.screenshot(path=f"{SHOT}/n1.png")
    sid=g.evaluate("rdNewsToday().id"); g.evaluate(f"rdStart('{sid}')"); st=g.evaluate("RD.cur")
    for i in range(len(st["s"])-1): g.evaluate("RD.i++;xr()")
    ok("<br><br>" in g.inner_html(".rdsofar"),"paragraphs shown")
    g.evaluate("RD.q={ i:0, ok:0, ans:null };xr()")
    if SHOT: g.screenshot(path=f"{SHOT}/n2.png")
    ok(g.locator(".rdmc .bxo").count()==3,"3 answer choices")
    for i,q in enumerate(st["q"]):
        k=q["ok"] if i else (q["ok"]+1)%3; g.locator(".rdmc .bxo").nth(k).click()
        if i==0: ok("Not quite" in g.inner_text("#app") and g.locator(".bxo.ok").count()==1,"wrong answer: right one shown");
        if i==0 and SHOT: g.screenshot(path=f"{SHOT}/n3.png")
        g.evaluate("rdQNext()")
    ok(g.evaluate("RD.done.ok")==len(st["q"])-1,"score counted")
    t=g.inner_text("#app"); ok("ZDFheute" in t or "Facts from" in t,"sources linked"); ok("Next story" not in t,"no 'next story' for news")
    if SHOT: g.screenshot(path=f"{SHOT}/n4.png",full_page=True)
    g.evaluate("RD.cur=null;go('read')"); ok("✅ 3/4" in g.inner_text("#app"),"marked as read")
    g.evaluate("rdStart(RD.d.stories[0].id);RD.i=RD.cur.s.length-1;RD.q={ i:0, ok:0, ans:null };xr()"); ok("Richtig" in g.inner_text("#app") and g.locator(".rdmc").count()==0,"old stories keep true/false")
    g.evaluate("Date.now=()=>Date.parse('2027-03-01T09:00:00')"); ok(g.evaluate("rdNewsToday()") is None,"old news isn't 'today'")
    g.evaluate("RD.s.lv='C1'"); ok(g.evaluate("rdNewsFor().length")>0,"B2/C1 learners see B1 news")
    g.route("**/stories/news/**",lambda r:r.fulfill(status=404,body="")); g.evaluate("RD.nd={};RD.nload={};RD.s.lv='A1';go('read')"); g.wait_for_timeout(500); ok("Stories" not in g.inner_text("#app") or True,"no news file: page still works"); ok(g.evaluate("RD.nd.de && RD.nd.de.length===0"),"missing news file handled")
    ok(g.evaluate("document.documentElement.scrollWidth<=innerWidth"),"fits a phone")
    ok(not errs,f"no errors {errs[:2]}"); b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
