"""Host opens their own invite link. Run: python3 -m http.server 8799 &  then  python3 tests/own_invite_app.py"""
import sys, os
from playwright.sync_api import sync_playwright
BASE=f"http://localhost:{sys.argv[1] if len(sys.argv)>1 else 8799}/?transport=local"; bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
with sync_playwright() as p:
    exe="/usr/bin/google-chrome"; b=p.chromium.launch(args=["--no-sandbox","--disable-background-timer-throttling","--disable-renderer-backgrounding"],**({"executable_path":exe} if os.path.exists(exe) else {}))
    ctx=b.new_context(viewport={"width":390,"height":844},locale="en-US"); errs=[]
    def page(c,url=BASE):
        g=c.new_page(); g.on("pageerror",lambda e:errs.append(str(e))); g.goto(url,wait_until="domcontentloaded"); g.wait_for_function("typeof bxOpen==='function'"); return g
    h=page(ctx); h.evaluate("bxOpen()"); h.fill("#oname","Yvette"); h.get_by_text("Create a challenge").click(); h.wait_for_function("O.status==='live'&&O.G"); code=h.evaluate("O.code")
    i=page(ctx,f"{BASE}&join={code}&g=br"); i.fill("#oname","Isabella"); i.get_by_text("Accept the challenge").click(); h.wait_for_function("O.G.players.length===2")
    # case 1: same phone opens the link while the first tab is still open -> straight back as host (saved session)
    saved=h.evaluate("sessionStorage.getItem('pt_online')")   # on real phones this is shared localStorage; test mode keeps tabs apart
    t2=page(ctx,f"{BASE}&join={code}&g=br"); t2.evaluate("([s,id])=>{sessionStorage.setItem('pt_online',s);sessionStorage.setItem('pt_id',id)}",[saved,h.evaluate("sessionStorage.getItem('pt_id')")]); t2.fill("#oname","Yvette"); t2.get_by_text("Accept the challenge").click(); t2.wait_for_function("O.status==='live'&&O.G")
    ok(t2.evaluate("O.role")=="host","own link: back as host, not a guest"); ok("Start the race" in t2.inner_text("#app"),"start button there")
    h.wait_for_function("O.role==='guest'",timeout=5000); ok(True,"old tab steps back")
    t2.wait_for_function("O.G.players.length===2&&bxReady()"); t2.evaluate("bxStart()"); i.wait_for_function("O.G&&O.G.phase==='br'",timeout=9000); ok(True,"race starts for Isabella")
    # case 2: saved session lost (old behaviour): guest with my own id sees the banner and can take over
    t2.evaluate("act({type:'bxend'});act({type:'lobby'})"); i.wait_for_function("O.G.phase==='lobby'")
    pid=h.evaluate("sessionStorage.getItem('pt_id')"); t3=page(ctx,BASE); t3.evaluate(f"sessionStorage.setItem('pt_id','{pid}');S.draft.name='Yvette';O.codeInput='{code}';onlineConnect('guest','{code}',null)"); t3.wait_for_function("O.G",timeout=9000)
    ok("You're the host of this room" in t3.inner_text("#app"),"banner explains it"); t3.get_by_text("Be the host here").click(); t3.wait_for_function("O.role==='host'&&O.status==='live'")
    ok("Start the race" in t3.inner_text("#app"),"took over as host"); t2.wait_for_function("O.role==='guest'",timeout=5000); ok(True,"other tab steps back")
    t3.wait_for_function("O.G.players.length===2&&bxReady()"); t3.evaluate("bxStart()"); i.wait_for_function("O.G.phase==='br'",timeout=9000); ok(i.evaluate("O.G.players.length")==2,"race starts, still 2 players")
    ok(not errs,f"no errors {errs[:2]}"); b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
