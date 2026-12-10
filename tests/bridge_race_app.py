"""Bridge Race: several phones in one browser (test transport, no internet needed).
Run: python3 -m http.server 8799 &  then  python3 tests/bridge_race_app.py [port]"""
import sys, os
from playwright.sync_api import sync_playwright
BASE=f"http://localhost:{sys.argv[1] if len(sys.argv)>1 else 8799}/?transport=local"
SHOT=os.environ.get("SHOT"); bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m)
    if not c: bad.append(m)
with sync_playwright() as p:
    exe="/usr/bin/google-chrome"
    b=p.chromium.launch(args=["--no-sandbox","--disable-background-timer-throttling","--disable-renderer-backgrounding","--disable-backgrounding-occluded-windows"],**({"executable_path":exe} if os.path.exists(exe) else {}))
    ctx=b.new_context(viewport={"width":390,"height":844},locale="en-US"); errs=[]
    def page(url=BASE):
        g=ctx.new_page(); g.on("pageerror",lambda e:errs.append(str(e))); g.goto(url,wait_until="domcontentloaded"); g.wait_for_function("typeof bxOpen==='function'"); return g
    def shot(g,name):
        if SHOT: g.screenshot(path=f"{SHOT}/{name}.png")
    h=page()
    h.evaluate("go('games')"); ok(h.get_by_text("Bridge Race").count()>0,"card on the Games tab"); shot(h,"0games")
    h.evaluate("bxOpen()"); h.fill("#oname","Yvette"); h.get_by_text("Create a challenge").click(); h.wait_for_function("O.status==='live'&&O.G")
    ok(h.evaluate("O.G.game")=="bridge","challenge opens a bridge room")
    code=h.evaluate("O.code"); inv=h.evaluate("bxInvite()"); ok(f"join={code}&g=br" in inv,"invite text has the link")
    def join(name):
        g=page(f"{BASE}&join={code}&g=br"); shot(g,"1join"); g.fill("#oname",name); g.get_by_text("Accept the challenge").click(); g.wait_for_function("O.G&&O.G.players.some(p=>p.id===O.me.id)",timeout=9000); return g
    a=join("Ana"); h.wait_for_function("O.G.players.length===2"); ok(h.evaluate("bxReady()"),"1v1: one player per team automatically"); shot(h,"2lobby")
    # question quality, every language and subject
    h.evaluate("vcLoadData()"); h.wait_for_function("VC.d")
    for L in ["de","es","en"]:
        for k in h.evaluate(f"Object.keys(BX_SUB.{L})"):
            for lv in ["A1","A2","B1"]:
                r=h.evaluate("""([L,k,lv])=>{ const o=O.G.bx; O.G.bx={...o,lang:L,subj:k,lvl:lv,rounds:20}; let q=[],e=''; try{q=bxBuild()}catch(x){e=String(x)} O.G.bx=o;
                  return { n:q.length, e, uniq:new Set(q.map(x=>x.t+(x.sub||''))).size, bad:q.filter(x=>!x.ans||!x.opts.includes(x.ans)||new Set(x.opts).size!==x.opts.length||x.opts.length<3||/undefined|null/.test(JSON.stringify(x))).map(x=>JSON.stringify(x)).slice(0,2) } }""",[L,k,lv])
                if r["n"]<25 or r["bad"] or r["e"] or r["uniq"]<15: ok(False,f"questions {L}/{k}/{lv}: {r}")
    ok(True,"questions built for every language, subject and level")
    def start(g=h): g.evaluate("bxStart()"); g.wait_for_function("O.G.phase==='br'")
    def vote(g,right,hostpg=h):
        g.evaluate("([r,ans])=>{ const o=O.G.br.q.opts; act({type:'bxvote',n:O.G.round,v:r?ans:o.find(x=>x!==ans)}) }",[right,hostpg.evaluate("O.G.br.q.ans")])
    h.evaluate("act({type:'bxset',len:5,rounds:10})"); start(); a.wait_for_function("O.G.phase==='br'")
    ok(a.evaluate("O.G.br.q.ans===undefined&&O.G.br.q.why===undefined"),"the other phone does not get the answer early"); shot(a,"3q")
    ok("0:" in a.inner_text("#otimer"),"timer runs on the guest's phone")
    vote(h,True); a.wait_for_timeout(300); ok(h.evaluate("O.G.br.stage")=="q" and h.evaluate("O.G.br.lock[0]"),"one team locked, the other still playing")
    vote(a,False); a.wait_for_function("O.G.br.stage==='show'"); ok(a.evaluate("O.G.br.pos.join()")=="1,0","right = one plank, wrong = stay"); a.wait_for_timeout(800); shot(a,"4show")
    for i in range(4):
        h.evaluate("act({type:'bxnext',n:O.G.round})"); h.wait_for_function("O.G.br.stage==='q'"); a.wait_for_function("O.G.br.stage==='q'"); vote(h,True); vote(a,i%2==0); h.wait_for_function("O.G.br.stage==='show'")
    ok(h.evaluate("JSON.stringify(O.G.br.win)")=="[0]","first team across wins"); h.evaluate("act({type:'bxnext',n:O.G.round})"); a.wait_for_function("O.G.phase==='bres'"); shot(a,"5res"); ok(a.evaluate("O.G.wins[0]")==1,"win counted")
    # rematch, both always right -> tie-break -> tie
    start()
    for i in range(30):
        if h.evaluate("O.G.phase")!="br": break
        a.wait_for_function(f"O.G.round==={h.evaluate('O.G.round')}&&O.G.br.stage==='q'"); vote(h,True); vote(a,True); h.wait_for_function("O.G.br.stage==='show'"); h.evaluate("act({type:'bxnext',n:O.G.round})")
    ok(h.evaluate("O.G.phase")=="bres" and h.evaluate("O.G.br.win.length")==2 and h.evaluate("O.G.round")==10,"level after 5 tie-break questions = tie")
    # time runs out, automatic next round
    h.evaluate("O.G.bx.secs=2;bxStart()"); h.wait_for_function("O.G.phase==='br'"); rr=h.evaluate("O.G.round"); vote(h,True)
    h.wait_for_function("O.G.br.stage==='show'",timeout=6000); ok(h.evaluate("O.G.br.pos.join()")=="1,0","time up: no answer = no plank"); h.wait_for_function(f"O.G.round==={rr+1}",timeout=12000); ok(True,"next round starts by itself")
    # guest reloads mid-race
    a.reload(wait_until="domcontentloaded"); a.wait_for_function("typeof resumeOnline==='function'"); a.evaluate("resumeOnline()"); a.wait_for_function("O.G&&O.G.phase==='br'",timeout=8000); ok(a.evaluate("bxTeam(O.me.id)")==1,"guest can reload and keep their team")
    h.reload(wait_until="domcontentloaded"); h.wait_for_function("typeof resumeOnline==='function'"); h.evaluate("resumeOnline()"); h.wait_for_function("O.G&&O.G.phase==='br'&&O.G.round>2",timeout=20000); ok(True,"host can reload and the race goes on")
    h.evaluate("act({type:'bxend'});act({type:'lobby'});act({type:'bxset',tn:2,sz:2,secs:30,len:8})")
    c,d=join("Omar"),join("Luz"); h.wait_for_function("O.G.players.length===4&&bxReady()"); ok(h.evaluate("[0,1].map(t=>O.G.players.filter(p=>p.tm===t).length).join()")=="2,2","2v2: teams filled")
    start(); c.wait_for_function("O.G.phase==='br'&&O.G.br.stage==='q'"); d.wait_for_function("O.G.phase==='br'&&O.G.br.stage==='q'")
    P=[h,a,c,d]; T={0:[],1:[]}
    for g in P: T[g.evaluate("bxTeam(O.me.id)")].append(g)
    vote(T[0][0],True); vote(T[0][1],False); h.wait_for_timeout(400); ok(not h.evaluate("O.G.br.lock[0]"),"teammates disagree: not locked")
    m=T[0][0]; m.evaluate("BX.scope='team';O.chatOpen=true;renderChat()"); m.fill("#chatin","Ich glaube: den"); m.evaluate("sendChat()"); m.wait_for_timeout(500)
    x=T[0][1]; x.evaluate("O.chatOpen=true;renderChat()"); e=T[1][0]; e.evaluate("O.chatOpen=true;renderChat()")
    ok("Ich glaube" in x.inner_text("#chatlist"),"teammate sees team chat"); ok("Ich glaube" not in e.inner_text("#chatlist"),"opponents don't see team chat"); shot(x,"6chat")
    x.set_viewport_size({"width":1280,"height":800}); x.wait_for_timeout(200); shot(x,"7desk"); x.set_viewport_size({"width":390,"height":844})
    vote(T[0][1],True); h.wait_for_function("O.G.br.lock[0]"); ok(True,"agreeing locks the answer"); vote(T[1][0],True); vote(T[1][1],True); h.wait_for_function("O.G.br.stage==='show'"); ok(h.evaluate("O.G.br.pos.join()")=="1,1","both teams move")
    h.evaluate("act({type:'bxend'});act({type:'lobby'});act({type:'bxset',tn:3,sz:3})"); ex=[join(f"P{i}") for i in range(5,10)]; h.wait_for_function("O.G.players.length===9"); h.evaluate("act({type:'bxmix'})"); ok(h.evaluate("[0,1,2].map(t=>O.G.players.filter(p=>p.tm===t).length).join()")=="3,3,3","3v3v3: nine players"); h.evaluate("O.chatOpen=false;renderOnline()"); shot(h,"8lobby9")
    ok(h.evaluate("document.documentElement.scrollWidth<=innerWidth"),"nothing spills off a phone screen")
    for w in ("ex","x"): pass
    ex[0].evaluate("act({type:'bxnext',n:1});act({type:'bxend'});act({type:'bxset',len:10})"); h.wait_for_timeout(300); ok(h.evaluate("O.G.bx.len")==8,"only the host changes settings")
    h.evaluate("act({type:'settings',game:'speak'})"); ok(h.evaluate("O.G.game")=="speak" and "Speak Up" in h.inner_text("#app"),"can switch back to Speak Up"); h.evaluate("act({type:'start'})"); h.wait_for_timeout(300); ok(h.evaluate("O.G.phase")=="turn","Speak Up still starts")
    real=[e for e in errs if "supabase" not in e.lower()]; ok(not real,f"no errors {real[:3]}")
    b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
