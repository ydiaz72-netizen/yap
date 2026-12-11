"""✂️ Split or Stick: gehen family. Run: python3 -m http.server 8799 &  then  python3 tests/split_gehen_app.py"""
import sys, os
from playwright.sync_api import sync_playwright
BASE=f"http://localhost:{sys.argv[1] if len(sys.argv)>1 else 8799}/"; SHOT=os.environ.get("SHOT"); bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
with sync_playwright() as p:
    exe="/usr/bin/google-chrome"; b=p.chromium.launch(args=["--no-sandbox"],**({"executable_path":exe} if os.path.exists(exe) else {}))
    g=b.new_page(viewport={"width":390,"height":844},locale="en-US"); errs=[]; g.on("pageerror",lambda e:errs.append(str(e)))
    g.goto(BASE,wait_until="domcontentloaded"); g.wait_for_function("typeof ssOpen==='function'")
    D=g.evaluate("SS_DECK.filter(c=>c.fam==='gehen')"); ok(len(D)>=25,f"{len(D)} gehen cards")
    ok(all(("[" in c["fix"]) and c["w"]["en"] and c["w"]["es"] and c["m"]["en"] and c["m"]["es"] for c in D),"every card has a fix, rule and meaning")
    ok(abs(sum(c["ok"] for c in D)-len(D)/2)<=3,"about half right, half wrong")
    g.evaluate("ssOpen()"); g.get_by_text("The gehen family").click(); ok("These stick" in g.inner_text("#app"),"rule table shown")
    if SHOT: g.screenshot(path=f"{SHOT}/g1.png",full_page=True)
    g.evaluate("ssStart()"); q=g.evaluate("SS.q"); ok(len(q)==15 and all(c.get("fam")=="gehen" for c in q),"15 gehen cards in a round")
    g.evaluate("ssAns(!SS.q[0].ok)"); ok("Not quite" in g.inner_text("#app"),"wrong answer explained")
    if SHOT: g.screenshot(path=f"{SHOT}/g2.png")
    for i in range(15):
        if i: g.evaluate("ssAns(!!SS.q[SS.i].ok)")
        g.evaluate("ssNext()")
    ok(g.evaluate("SS.done") and g.evaluate("SS.s.best[3]")>0,"round finishes, best score saved for gehen")
    g.evaluate("SS.q=null;SS.done=false;SS.lvl=2;ssStart()"); ok(not any(c.get("fam") for c in g.evaluate("SS.q")),"Mix level unchanged (no gehen cards)")
    g.evaluate("SS.q=null;SS.lvl=1;ssStart()"); ok(all(c["lvl"]==1 and not c.get("fam") for c in g.evaluate("SS.q")),"Easy level unchanged")
    g.evaluate("ssStop();SS.q=null;SS.lvl=3;xr()"); ok(g.evaluate("document.documentElement.scrollWidth<=innerWidth"),"fits a phone")
    ok(not errs,f"no errors {errs[:2]}"); b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
