"""PonteTalk: 🌉 Bridge Report mistakes show the word, every wrong answer, tries and fixed/not (sql/bridge_report.sql).
Run: python3 -m http.server 8799 (repo root), then python3 tests/report_mistakes_app.py"""
import asyncio, sys
from playwright.async_api import async_playwright
URL = "http://localhost:8799/index.html"
R = []
def ok(name, cond, got=""): R.append((name, bool(cond))); print(("✅" if cond else "❌"), name, "" if cond else got)
MIST_NEW = """[{s:'sb:vend',g:'sb',i:'Ich komme zur Party, wenn ich Zeit habe.',w:'Ich komme zur Party wenn habe ich Zeit.',r:'Ich komme zur Party, wenn ich Zeit habe.',x:2,m:2,f:false,ws:['Ich komme zur Party wenn habe ich Zeit.','ich komme zur Party, wenn Zeit Ich habe.']},
 {s:'case:dat',g:'cards',i:'Haus',w:'den',r:'dem',x:1,m:1,f:false,ws:['den']},
 {s:'gender',g:'cards',i:'Boden',w:'das',r:'der',x:3,m:2,f:true,ws:['das','die']}]"""
MIST_OLD = """[{s:'gender',g:'cards',i:'Boden',w:'die',r:'der'}]"""
SETUP = """(mist)=>{ NB.timer=NB.timer||1; A.user={id:'me'}; A.status='in'; A.profile={display_name:'Yvette'};
  const q=new Proxy(function(){},{ get:(t,k)=>k==='then'?(r=>r({data:[],error:null})):(()=>q), apply:()=>q });
  A.sb={ from:()=>q, rpc:async()=>({data:null,error:null}) };
  BR.lang=brLang(); BR.d={ total:50, cur:{n:20,ok:12,days:3,secs:1800,words:5,sent:4,dayset:[]}, prev:{n:0,ok:0}, skills:[{s:'gender',w:'cur',n:5,ok:3}], mist:eval(mist) }; BR.dl={}; BR.dl[BR.lang]=BR.d; BR.at=Date.now();
  window._w=null; window.open=()=>{ const w={ html:'', document:{ write(h){ w.html+=h; }, open(){}, close(){} }, focus(){}, print(){} }; window._w=w; return w; };
  go('report'); }"""
async def main():
    async with async_playwright() as p:
        br = await p.chromium.launch(executable_path="/usr/bin/google-chrome", args=["--no-sandbox"])
        pg = await br.new_page(viewport={"width": 390, "height": 900}); errs = []
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto(URL); await pg.wait_for_timeout(800)
        await pg.evaluate(SETUP, MIST_NEW); await pg.wait_for_timeout(400)
        t = await pg.inner_text("body")
        ok("1. Summary: 2 still to fix · 1 fixed", "2 still to fix · 1 fixed" in t, t[-800:])
        ok("2. Word shown for a gender card (Boden)", await pg.locator(".brmis .brmq b:has-text('Boden')").count() == 1)
        ok("3. Every wrong answer shown", await pg.locator(".brmis s:has-text('wenn Zeit Ich habe')").count() == 1 and await pg.locator(".brmis s:has-text('habe ich Zeit')").count() == 1)
        ok("4. Fixed after 2 mistakes + 3 tries", "fixed after 2 mistakes" in t and "3 tries" in t)
        ok("5. Not fixed yet shows wrong 2×", "wrong 2×, not fixed yet" in t)
        ok("6. Sentence not repeated above itself", await pg.locator(".brmis .brmq b:has-text('Ich komme zur Party')").count() == 0)
        await pg.click("button:has-text('Download PDF')"); await pg.wait_for_timeout(300)
        h = await pg.evaluate("_w&&_w.html") or ""
        ok("7. PDF has tries, fixed and the word", "fixed after 2 mistakes" in h and "3 tries" in h and "Boden" in h and "2 still to fix" in h, h[:200])
        await pg.evaluate(SETUP, MIST_OLD); await pg.wait_for_timeout(300)
        t = await pg.inner_text("body")
        ok("8. Before the SQL update: still works, no counts", "Boden" in t and "tries" not in t and "still to fix" not in t)
        ok("9. No page errors", not errs, errs)
        await br.close()
    bad = [n for n, c in R if not c]; print(f"\n{len(R)-len(bad)}/{len(R)} passed"); sys.exit(1 if bad else 0)
asyncio.run(main())
