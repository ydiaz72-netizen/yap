"""✂️ Split or Stick: 🧬 What the prefix means (an/aus, ein/aus, auf/zu, ab, zurück/weg, mit). Run: python3 -m http.server 8799 &  then  python3 tests/split_dna_app.py"""
import sys, os
from playwright.sync_api import sync_playwright
BASE=f"http://localhost:{sys.argv[1] if len(sys.argv)>1 else 8799}/"; SHOT=os.environ.get("SHOT"); bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
with sync_playwright() as p:
    exe="/usr/bin/google-chrome"; b=p.chromium.launch(args=["--no-sandbox"],**({"executable_path":exe} if os.path.exists(exe) else {}))
    g=b.new_page(viewport={"width":390,"height":844},locale="en-US"); errs=[]; g.on("pageerror",lambda e:errs.append(str(e)))
    g.goto(BASE,wait_until="domcontentloaded"); g.wait_for_function("typeof ssOpen==='function'")
    D=g.evaluate("SS_DECK.filter(c=>c.fam==='dna')"); ok(len(D)>=30,f"{len(D)} prefix-meaning cards")
    ok(all(("[" in c["fix"]) and c["w"]["en"] and c["w"]["es"] and c["m"]["en"] and c["m"]["es"] for c in D),"every card: fix, tip and meaning in en + es")
    g.evaluate("ssOpen()"); g.get_by_text("What the prefix means").first.click(); t=g.inner_text("#app")
    ok(all(x in t for x in ["an = on","ein = in","auf = open, up","ab = off, away","zurück = back","mit = along, with","English cousins","exclude"]),"lesson table: all 7 groups")
    if SHOT: g.screenshot(path=f"{SHOT}/d1.png",full_page=True)
    g.evaluate("ssStart()"); q=g.evaluate("SS.q"); ok(len(q)==15 and all(c.get("fam")=="dna" for c in q),"15 prefix cards in a round")
    ok("Does the German mean this?" in g.inner_text("#app") and g.locator("#sscard .ssmean").count()==1,"card shows the meaning before you answer")
    if SHOT: g.screenshot(path=f"{SHOT}/d2.png")
    g.evaluate("ssAns(!SS.q[0].ok)"); t=g.inner_text("#app"); ok("Not quite" in t and ("wrong prefix" in t or "that's what it means" in t),"answer explained")
    for i in range(15):
        if i: g.evaluate("ssAns(!!SS.q[SS.i].ok)")
        g.evaluate("ssNext()")
    ok(g.evaluate("SS.done") and g.evaluate("SS.s.best[4]")>0,"round finishes, best score saved")
    g.evaluate("SS.q=null;SS.done=false;SS.lvl=2;ssStart()"); ok(not any(c.get("fam") for c in g.evaluate("SS.q")),"Mix level unchanged")
    g.evaluate("SS.q=null;SS.lvl=3;ssStart()"); ok(all(c.get("fam")=="gehen" for c in g.evaluate("SS.q")),"gehen level unchanged")
    g.evaluate("ssStop();SS.q=null;SS.lvl=4;UI='es';xr()"); ok("adelgazar" in g.inner_text("#app"),"Spanish meanings")
    ok(g.evaluate("document.documentElement.scrollWidth<=innerWidth"),"fits a phone")
    ok(not errs,f"no errors {errs[:2]}"); b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
