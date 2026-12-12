"""Checks (and tidies) stories/news/<lang>.json before it is published.
Usage: python3 tools/news_check.py [stories/news/de.json]   -> exit code 0 = OK
Tidies: newest first, keeps the last 60 days. Everything else must be fixed by hand."""
import json, sys, re, datetime
p = sys.argv[1] if len(sys.argv) > 1 else "stories/news/de.json"
d = json.load(open(p, encoding="utf8"))
err = []
PALS = {"bruno","fina","kiko","lula","ola","otto","pia","rosa","tomo","zuzu"}
MAXW = {"A1": 10, "A2": 14, "B1": 20}
def need_tr(o, where):
    if not isinstance(o, dict) or not all(isinstance(o.get(k), str) and o[k].strip() for k in ("en", "es")): err.append(f"{where}: needs en + es translations")
def clean(t, where):
    if not isinstance(t, str) or not t.strip(): err.append(f"{where}: empty text"); return
    if re.search(r"[<>{}]|https?:", t): err.append(f"{where}: no HTML, braces or links in text")
if not isinstance(d, dict) or not isinstance(d.get("stories"), list): sys.exit("file must be {\"v\":..., \"stories\":[...]}")
seen = set(); today = datetime.date.today()
for i, s in enumerate(d["stories"]):
    w = f"story {i} ({s.get('id')})"
    try: day = datetime.date.fromisoformat(s.get("date", ""))
    except Exception: err.append(f"{w}: date must be YYYY-MM-DD"); continue
    if day > today + datetime.timedelta(days=1): err.append(f"{w}: date is in the future")
    lv = s.get("lv")
    if lv not in MAXW: err.append(f"{w}: lv must be A1, A2 or B1"); continue
    if s.get("id") != f"n-{s['date']}-{lv.lower()}": err.append(f"{w}: id must be n-{s['date']}-{lv.lower()}")
    if s.get("id") in seen: err.append(f"{w}: duplicate id")
    seen.add(s.get("id"))
    if s.get("pal") not in PALS: err.append(f"{w}: pal must be one of {sorted(PALS)}")
    if not isinstance(s.get("title"), dict) or not s["title"].get("de"): err.append(f"{w}: title.de missing")
    else: clean(s["title"]["de"], w + " title"); need_tr(s["title"], w + " title")
    S = s.get("s") or []
    if not 6 <= len(S) <= 10: err.append(f"{w}: 6 to 10 sentences (3 short paragraphs)")
    for j, x in enumerate(S):
        clean(x.get("de"), f"{w} sentence {j+1}"); need_tr(x.get("tr"), f"{w} sentence {j+1}")
        n = len(str(x.get("de", "")).split())
        if n > MAXW[lv]: err.append(f"{w} sentence {j+1}: {n} words, max {MAXW[lv]} for {lv}")
    if not any(x.get("p") for x in S[1:]): err.append(f"{w}: mark where paragraphs 2 and 3 start with \"p\": 1")
    Q = s.get("q") or []
    if not 3 <= len(Q) <= 5: err.append(f"{w}: 3 to 5 questions")
    for j, q in enumerate(Q):
        clean(q.get("de"), f"{w} question {j+1}"); need_tr(q.get("tr"), f"{w} question {j+1}")
        o = q.get("o") or []
        if len(o) != 3: err.append(f"{w} question {j+1}: exactly 3 options")
        for k, x in enumerate(o): clean(x.get("de"), f"{w} q{j+1} option {k+1}"); need_tr(x.get("tr"), f"{w} q{j+1} option {k+1}")
        if len({x.get("de") for x in o}) != len(o): err.append(f"{w} question {j+1}: options must differ")
        if not isinstance(q.get("ok"), int) or isinstance(q.get("ok"), bool) or not 0 <= q["ok"] < len(o): err.append(f"{w} question {j+1}: ok = index of the right option (0, 1 or 2)")
    for j, k in enumerate(s.get("kw") or []):
        clean(k.get("w"), f"{w} word {j+1}"); need_tr(k.get("tr"), f"{w} word {j+1}"); clean(k.get("ex"), f"{w} word {j+1} example"); need_tr(k.get("xt"), f"{w} word {j+1} example meaning (xt)")
    if not 2 <= len(s.get("kw") or []) <= 5: err.append(f"{w}: 2 to 5 key words")
    src = s.get("src") or []
    if not src or not all(isinstance(x, dict) and x.get("n") and str(x.get("u", "")).startswith("https://") for x in src): err.append(f"{w}: src needs at least one source with name and https link")
if err: print("\n".join("❌ " + e for e in err)); sys.exit(1)
cut = (today - datetime.timedelta(days=60)).isoformat()
d["stories"] = sorted([s for s in d["stories"] if s["date"] >= cut], key=lambda s: (s["date"], -["A1","A2","B1"].index(s["lv"])), reverse=True)
d["v"] = d["stories"][0]["date"] if d["stories"] else ""
json.dump(d, open(p, "w", encoding="utf8"), ensure_ascii=False, indent=1)
print(f"✅ {len(d['stories'])} news stories OK, newest {d['v']}")
