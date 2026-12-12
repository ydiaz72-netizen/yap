"""PonteTalk: 📧 Nudge → 🎓 Teachers tab (sql/teacher_nudge.sql + send-nudge kind "teach").
Run: python3 -m http.server 8799 (repo root), then python3 tests/teacher_nudge_app.py"""
import asyncio, sys
from playwright.async_api import async_playwright
URL = "http://localhost:8799/index.html"
R = []
def ok(name, cond, got=""): R.append((name, bool(cond))); print(("✅" if cond else "❌"), name, "" if cond else got)

SETUP = """(fnv)=>{ NB.timer=NB.timer||1; A.user={id:'me'}; A.profile={display_name:'Yvette Diaz'}; RF.d={code:'yvet1'};
  window._calls=[]; const q=new Proxy(function(){},{ get:(t,k)=>k==='then'?(r=>r({data:[],error:null})):(()=>q), apply:()=>q }); A.sb={ from:()=>q, rpc:async(fn,a)=>{ _calls.push([fn,a]);
      if(fn==='pt_admin_incomplete') return {data:[{user_id:'u1',name:'Ana',email:'ana@x.de',joined:'2026-11-01',nudged_at:null,times:0}],error:null};
      if(fn==='pt_admin_nudge_stats') return {data:[{nudged:3,completed:1}],error:null};
      return {data:null,error:null}; },
    functions:{ invoke:async(n,o)=>{ _calls.push(['fn',o.body]); const b=o.body;
      if(b.preview) return {data:{subject:fnv==='new'&&b.kind==='teach'?'Do you teach languages? Tutor Studio is for you 🎓':'One step left',html:fnv==='new'&&b.kind==='teach'?'<p>Tutor Studio</p>':'<p>languages</p>'},error:null};
      return {data:{sent:1},error:null}; } } };
  window._open=[]; window.open=(u)=>{ _open.push(u); return null; };
  ND.prev={}; ND.subj={}; ndKind('teach'); ndOpen(); }"""

async def main():
    async with async_playwright() as p:
        br = await p.chromium.launch(executable_path="/usr/bin/google-chrome", args=["--no-sandbox"])
        pg = await br.new_page(viewport={"width": 390, "height": 900}); errs = []
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto(URL); await pg.wait_for_timeout(800)
        await pg.evaluate(SETUP, "new"); await pg.wait_for_timeout(500)
        ok("1. Third tab 🎓 Teachers", await pg.locator("button.chip.on:has-text('Teachers')").count() == 1)
        c = await pg.evaluate("_calls.filter(c=>c[0]==='pt_admin_incomplete').pop()")
        ok("2. Loads members with kind teach", c and c[1]["p_kind"] == "teach", c)
        ok("3. Stats say 'Applied for Tutor Studio'", "Applied for Tutor Studio" in await pg.inner_text("body"))
        t = await pg.inner_text("#ndTeachTxt")
        ok("4. Share message lists Tutor Studio + invite link", "Tutor Studio" in t and "?go=tutor&i=yvet1" in t and t.strip().endswith("Yvette"), t)
        await pg.click("button:has-text('WhatsApp')")
        u = await pg.evaluate("_open.pop()") or ""
        ok("5. WhatsApp opens with the message", u.startswith("https://wa.me/?text=") and "go%3Dtutor" in u, u[:120])
        await pg.click("button.chip:has-text('Español') >> nth=0"); await pg.wait_for_timeout(300)
        ok("6. Spanish message", "¿Enseñas idiomas?" in await pg.inner_text("#ndTeachTxt"))
        ok("7a. Nobody ticked at first", await pg.locator("button:has-text('Send to 0 people')[disabled]").count() == 1)
        await pg.click(".mwrow input[type=checkbox]"); await pg.wait_for_timeout(200)
        ok("7. Tick Ana → send button for 1 person", await pg.locator("button:has-text('Send to 1 person'):not([disabled])").count() == 1)
        # old edge function: must not send the wrong email
        await pg.evaluate(SETUP, "old"); await pg.wait_for_timeout(500)
        ok("8. Old send-nudge: warning and sending is blocked", "old version" in await pg.inner_text("body") and await pg.locator("button:has-text('Send to')[disabled]").count() == 1)
        # other tabs still fine
        await pg.click("button:has-text('No free times')"); await pg.wait_for_timeout(400)
        ok("9. No free times tab unchanged (no share card)", await pg.locator("#ndTeachTxt").count() == 0 and "Added times since" in await pg.inner_text("body"))
        ok("10. Bell text for teach_nudge", "Tutor Studio" in await pg.evaluate("nbText({kind:'teach_nudge',data:{}})"))
        ok("11. No page errors", not errs, errs)
        await br.close()
    bad = [n for n, c in R if not c]; print(f"\n{len(R)-len(bad)}/{len(R)} passed"); sys.exit(1 if bad else 0)
asyncio.run(main())
