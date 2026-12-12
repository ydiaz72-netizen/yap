"""PonteTalk: 📄 Export mistakes on the Tutor Studio student page (tutor_mistakes.sql).
Run: python3 -m http.server 8799 (repo root), then python3 tests/tutor_export_app.py"""
import asyncio, sys
from playwright.async_api import async_playwright
URL = "http://localhost:8799/index.html"
R = []
def ok(name, cond, got=""): R.append((name, bool(cond))); print(("✅" if cond else "❌"), name, "" if cond else got)

SETUP = """(mode)=>{ NB.timer=NB.timer||1; A.user={id:'t1'}; A.profile={display_name:'Yvette',tutor_on:true};
  window._calls=[]; A.sb={ rpc:async(fn,a)=>{ _calls.push([fn,a]);
    if(fn==='pt_tutor_mistakes'){ if(mode==='missing') return {data:null,error:{message:'Could not find the function public.pt_tutor_mistakes in the schema cache'}};
      if(mode==='none') return {data:[],error:null};
      return {data:Array.from({length:12},(_,i)=>({s:i%2?'gender':'vocab',lang:'de',i:'Wort '+i,w:'falsch '+i,r:'richtig <'+i+'>',at:new Date().toISOString()})),error:null}; }
    return {data:[],error:null}; } };
  TU.board=[{id:7,name:'Jackson',group:'A1',since:'2026-11-01',last_at:new Date().toISOString(),n:40,ok:25,secs:900,days:5,perday:[],
    skills:[{s:'gender',lang:'de',n:10,ok:4},{s:'vocab',lang:'de',n:30,ok:21}],
    mist:[{s:'gender',i:'Tisch',w:'die Tisch',r:'der Tisch',at:new Date().toISOString()}]}];
  TU.sel=7; window._opened=[]; window.open=(u)=>{ const w={ closed:false, html:'', document:{ write(h){ w.html+=h; }, open(){ w.html=''; }, close(){} }, close(){ w.closed=true; } }; _opened.push([u,w]); return w; };
  window._shared=null; navigator.share=(d)=>{ window._shared=d.text; return Promise.resolve(); };
  go('tstud'); }"""

async def main():
    async with async_playwright() as p:
        br = await p.chromium.launch(executable_path="/usr/bin/google-chrome", args=["--no-sandbox"])
        pg = await br.new_page(viewport={"width": 390, "height": 844}); errs = []
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto(URL); await pg.wait_for_timeout(800)
        await pg.evaluate(SETUP, "full"); await pg.wait_for_timeout(300)
        ok("1. Export button on the student page", await pg.locator("button:has-text('Export mistakes')").count() == 1)
        ok("2. Export chip on Latest mistakes card", await pg.locator("h3 button:has-text('Export')").count() == 1)
        await pg.click("button:has-text('Export mistakes')"); await pg.wait_for_timeout(200)
        ok("3. Sheet opens with 7/14/30 days", await pg.locator("#txSheet button:has-text('30 days')").count() == 1)
        await pg.click("#txSheet button:has-text('30 days')")
        await pg.click("#txSheet button:has-text('Open review sheet')"); await pg.wait_for_timeout(400)
        c = await pg.evaluate("_calls.filter(c=>c[0]==='pt_tutor_mistakes').pop()")
        ok("4. Asks server for that student and 30 days", c and c[1]["p_id"] == 7 and c[1]["p_days"] == 30, c)
        h = await pg.evaluate("_opened[0][1].html")
        ok("5. Sheet has name, 12 mistakes, answer key", "Jackson" in h and "Wort 11" in h and "Answers" in h and h.count('class="q"') == 12, h[:300])
        ok("6. Answers are escaped", "richtig &lt;3&gt;" in h and "richtig <3>" not in h)
        ok("7. Weak topic der/die/das listed", "der / die / das" in h and "4/10" in h)
        ok("8. Print button + A4", "window.print()" in h and "size:A4" in h)
        await pg.click("#txSheet button:has-text('Send as text')"); await pg.wait_for_timeout(300)
        t = await pg.evaluate("_shared") or ""
        ok("9. Text version for WhatsApp", "Jackson" in t and "✓ richtig <0>" in t and "✗ falsch 0" in t, t[:200])
        # old database: function missing → uses the 6 latest mistakes
        await pg.evaluate("document.getElementById('txSheet')&&txSheet.remove()"); await pg.evaluate(SETUP, "missing"); await pg.wait_for_timeout(200)
        await pg.click("button:has-text('Export mistakes')"); await pg.click("#txSheet button:has-text('Open review sheet')"); await pg.wait_for_timeout(400)
        h = await pg.evaluate("_opened[0][1].html")
        ok("10. Without the SQL step it still works (latest mistakes)", "die Tisch" in h and "der Tisch" in h, h[:200])
        await pg.evaluate("txSheet.remove()"); await pg.evaluate(SETUP, "none"); await pg.wait_for_timeout(200)
        await pg.click("button:has-text('Export mistakes')"); await pg.click("#txSheet button:has-text('Open review sheet')"); await pg.wait_for_timeout(400)
        ok("11. No mistakes: friendly message, no empty sheet", await pg.evaluate("_opened[0][1].closed"))
        await pg.evaluate("UI='es'; txSheet.remove(); render()"); await pg.wait_for_timeout(200)
        ok("12. Spanish label", await pg.locator("button:has-text('Exportar errores')").count() == 1)
        ok("13. No page errors", not errs, errs)
        await br.close()
    bad = [n for n, c in R if not c]; print(f"\n{len(R)-len(bad)}/{len(R)} passed"); sys.exit(1 if bad else 0)
asyncio.run(main())
