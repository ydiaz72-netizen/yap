"""Bridge League in the app against a real Postgres with sql/bridge_teams.sql (never production).
Run: PSQL="psql -h /tmp -p 5499 -U postgres" python3 tests/bridge_league_app.py 8799"""
import sys, os, json, subprocess, uuid, shlex
from playwright.sync_api import sync_playwright
PORT=sys.argv[1]; BASE=f"http://localhost:{PORT}/?transport=local"; PSQL=shlex.split(os.environ["PSQL"]); SHOT=os.environ.get("SHOT"); bad=[]; n=0
def ok(c,m):
    global n; n+=1; print("✅" if c else "❌",m); (None if c else bad.append(m))
def sql(q): 
    r=subprocess.run(PSQL+["-qAt","-v","ON_ERROR_STOP=1","-c",q],capture_output=True,text=True); return r.returncode,r.stdout.strip(),r.stderr
def lit(v): return "null" if v is None else ("true" if v else "false") if isinstance(v,bool) else str(v) if isinstance(v,int) else "'"+str(v).replace("'","''")+"'"
def rpc(uid,fn,args):
    if not fn.startswith("pt_tl_"): return {"data":None,"error":None}
    q=f"set request.jwt.claim.sub='{uid}'; set role authenticated; select public.{fn}("+",".join(f"{k}=>{lit(v)}" for k,v in (args or {}).items())+")"
    c,o,e=sql(q)
    if c: return {"data":None,"error":{"message":e}}
    try: return {"data":json.loads(o),"error":None}
    except Exception: return {"data":o or None,"error":None}
sql("grant usage on schema public to authenticated; grant usage on schema auth to authenticated; grant execute on function auth.uid() to authenticated")
with sync_playwright() as p:
    exe="/usr/bin/google-chrome"; b=p.chromium.launch(executable_path=exe,args=["--no-sandbox","--disable-background-timer-throttling","--disable-renderer-backgrounding"]); ctx=b.new_context(viewport={"width":390,"height":844},locale="en-US"); errs=[]
    def user(name,url=BASE,sign=True):
        u=str(uuid.uuid4()); sql(f"insert into auth.users values('{u}','x',now()); insert into profiles values('{u}','{name}','Europe/Berlin')")
        g=ctx.new_page(); g.on("pageerror",lambda e:errs.append(str(e))); g.expose_function("pyRpc",lambda f,a:rpc(u,f,a)); g.goto(url,wait_until="domcontentloaded"); g.wait_for_function("typeof tlOpen==='function'&&A.status!=='loading'",timeout=15000)
        g.evaluate("window.useLocalTransport=()=>true")
        if sign: login(g,u,name)
        return g,u
    def login(g,u,name): g.evaluate("([u,n])=>{ A.user={id:u}; A.status='in'; A.profile={display_name:n}; A.sb={rpc:(f,a)=>pyRpc(f,a||{}),from:()=>{ const q=new Proxy(function(){},{ get:(o,k)=>k==='then'?(f=>Promise.resolve({data:null,error:null}).then(f)):()=>q }); return q; },channel:()=>({on(){return this},subscribe(){return this},send(){}})}; S.draft.name=n; }",[u,name])
    def shot(g,x):
        if SHOT: g.wait_for_timeout(300); g.screenshot(path=f"{SHOT}/L{x}.png",full_page=True)
    a,ua=user("Yvette"); a.evaluate("go('games')"); a.get_by_text("Weekly challenge for teams").click(); a.wait_for_function("TL.list!==null"); a.get_by_text("Create a league").click(); a.fill("#tlName","Erfurt <b>A1</b>"); a.fill("#tlTeam","Die Löwen"); a.get_by_text("A2",exact=True).click(); ok(a.input_value("#tlName")=="Erfurt <b>A1</b>","typing survives choosing a level"); a.get_by_text("A1",exact=True).click(); shot(a,1)
    a.get_by_role("button",name="Create league").click(); a.wait_for_function("TL.d"); code=a.evaluate("TL.code"); ok(a.locator("h2 b").count()==0,"names are shown safely"); ok(a.evaluate("location.search").endswith(code),"the address has the league code"); ok(f"league={code}" in a.evaluate("tlInvite()"),"invite has the link"); shot(a,2)
    # guest opens the link, signed out
    g,ug=user("Ana",f"http://localhost:{PORT}/?league={code}",sign=False); g.wait_for_function("S.screen==='account'",timeout=15000); ok("join the league" in g.inner_text("#app"),"signed out: asked to sign in first"); login(g,ug,"Ana"); g.evaluate("authReturn()"); g.wait_for_function("TL.d"); ok("Make your own team" in g.inner_text("#app"),"after sign-in: back in the league"); shot(g,3)
    g.fill("#tlTeam2","die löwen"); g.get_by_text("Create team and join").click(); g.wait_for_function("TL.err"); ok("taken" in g.inner_text("#app"),"same team name refused in plain words"); g.fill("#tlTeam2","Tiger"); g.get_by_text("Create team and join").click(); g.wait_for_function("TL.d.my_team")
    c,uc=user("Omar"); c.evaluate(f"tlOpen('{code}')"); c.wait_for_function("TL.d"); c.get_by_text("Join this team").first.click(); c.wait_for_function("TL.d.my_team"); ok(True,"third person joins an existing team")
    def play(g,right,stop=20):
        g.evaluate("tlPlay()"); g.wait_for_function("TL.play&&TL.play.pick===null"); st=g.evaluate("TL.play.n")
        for i in range(st,stop):
            g.evaluate("r=>{ const q=TL.play.qs[TL.play.n]; tlPick(q.opts.findIndex(o=>r?o===q.ans:o!==q.ans)) }",i<right); g.wait_for_function("TL.play.saved"); 
            if i==0: shot(g,4)
            g.evaluate("tlNext()")
    qa=lambda g:g.evaluate("JSON.stringify(TL.play.qs)")
    a.evaluate("tlPlay()"); a.wait_for_function("TL.play"); g.evaluate("tlPlay()"); g.wait_for_function("TL.play"); ok(qa(a)==qa(g) and a.evaluate("TL.play.qs.length")==20,"everyone gets the same 20 questions")
    r=g.evaluate("""()=>{ let bad=[]; for(const l of ['de','es','en']) for(const k of tlSubs(l)) for(const v of ['A1','A2','B1']){ const q=tlQs('X|'+l+k+v,{lang:l,subj:k,lvl:v}), q2=tlQs('X|'+l+k+v,{lang:l,subj:k,lvl:v}); if(q.length!==20||new Set(q.map(x=>x.t+(x.sub||''))).size<18||q.some(x=>!x.opts.includes(x.ans))||JSON.stringify(q)!==JSON.stringify(q2)) bad.push(l+k+v+q.length); } return bad }"""); ok(not r,f"20 good questions for every subject, always the same {r}")
    ok(g.evaluate("/native code/.test(String(Math.random))"),"random numbers back to normal")
    play(a,20,5); a.evaluate("tlStop()"); a.wait_for_function("!TL.play&&TL.d.play&&TL.d.play.n===5"); ok("Continue (5/20)" in a.inner_text("#app"),"can stop and continue later"); play(a,18); ok(a.evaluate("TL.play.score")==18 and "18 / 20" in a.inner_text("#app"),"finish: 18 of 20"); shot(a,5)
    g.evaluate("tlStop()"); play(g,20); g.evaluate("tlStop()"); g.wait_for_function("!TL.play&&TL.d.play.n===20"); ok(g.evaluate("TL.d.teams[0].name")=="Tiger" or g.evaluate("TL.d.teams[0].pts")==100,"table: best average first"); shot(g,6)
    ok("Done! 20 of 20" in g.inner_text("#app"),"played: no second try"); g.evaluate("tlPlay()"); g.wait_for_timeout(500); ok(g.evaluate("TL.play")is None,"can't start over"); g.evaluate("tlPlay(1)"); g.wait_for_function("TL.play"); g.evaluate("tlPick(0)"); g.evaluate("tlStop()"); g.wait_for_function("!TL.play"); ok(g.evaluate("TL.d.play.score")==20,"practice changes nothing")
    # offline while saving
    c.evaluate("tlPlay()"); c.wait_for_function("TL.play"); c.evaluate("window._r=A.sb.rpc;A.sb.rpc=async()=>{throw new Error('Failed to fetch')};tlPick(0)"); c.wait_for_function("TL.play.err"); ok("Save again" in c.inner_text("#app"),"no internet: nothing lost, save again"); c.evaluate("A.sb.rpc=window._r;tlSave()"); c.wait_for_function("TL.play.saved"); ok(True,"saved after reconnecting"); c.evaluate("tlStop()")
    # live race bonus
    a.evaluate("tlStop();tlRace()"); a.fill("#oname","Yvette"); a.get_by_text("Create a challenge").click(); a.wait_for_function("O.status==='live'&&O.G"); ok(a.evaluate("O.G.lg")==code and a.evaluate("O.G.bx.subj")==a.evaluate("TL.d.subj"),"league race uses this week's subject")
    rc=a.evaluate("O.code"); g.evaluate(f"O.pre='bridge';O.codeInput='{rc}';go('online');joinOnline()"); a.wait_for_function("O.G.players.length===2"); a.evaluate("act({type:'bxset',len:5});bxStart()"); a.wait_for_function("O.G.phase==='br'")
    for i in range(5):
        g.wait_for_function(f"O.G.round==={i+1}&&O.G.br.stage==='q'"); a.evaluate("act({type:'bxvote',n:O.G.round,v:O.G.br.q.ans})"); ans=a.evaluate("O.G.br.q.ans"); g.evaluate("x=>act({type:'bxvote',n:O.G.round,v:O.G.br.q.opts.find(o=>o!==x)})",ans); a.wait_for_function("O.G.br.stage==='show'"); a.evaluate("act({type:'bxnext',n:O.G.round})")
    g.wait_for_function("O.G.phase==='bres'"); g.wait_for_timeout(1500); d=rpc(ua,"pt_tl_get",{"p_code":code})["data"]; ok([t["wins"] for t in d["teams"] if t["name"]=="Die Löwen"]==[1],"race won: +5 for the team, sent by the app itself")
    ok(g.evaluate("document.documentElement.scrollWidth<=innerWidth"),"fits a phone screen")
    a.evaluate(f"onlineLeave();tlOpen('{code}')"); a.wait_for_function("TL.d"); a.evaluate("TL.edit=true;tlDraw()"); ok(a.get_by_label("Remove Ana").count()==1,"owner can remove people"); a.evaluate("tlEdit('subj','dat')"); a.wait_for_function("TL.d.own_subj==='dat'"); shot(a,7)
    a.evaluate("tlDel()"); a.click("#tlY"); a.wait_for_function("!TL.code&&TL.list&&TL.list.length===0"); ok(sql("select count(*) from tl_members")[1]=="0","owner deletes the league")
    ok(a.evaluate("location.search")in("","?transport=local"),"address cleaned")
    real=[e for e in errs if "supabase" not in e.lower()]; ok(not real,f"no errors {real[:3]}"); b.close()
print(f"{n-len(bad)}/{n}"); sys.exit(1 if bad else 0)
