# 📰 News of the day (Easy reads)

One real news story a day, written **in our own words** in easy German, at A1, A2 and B1.
A scheduled task adds it every morning; the app shows it at the top of 📖 Easy reads.

## Rules
- Facts from reliable news sites (tagesschau.de, ZDFheute, Deutschlandfunk, dpa reports…). **Never copy their sentences**: write new, simple ones. Link the sources in `src`.
- Pick a calm, useful story (everyday life, transport, weather, culture, science, sport, Germany, Europe). No violence, crime, disasters, deaths or party-political fights. Stay neutral.
- Same story for all three levels, 6–10 sentences in 3 short paragraphs (`"p": 1` on the first sentence of paragraphs 2 and 3).
- Max words per sentence: A1 10 · A2 14 · B1 20. A1 = present tense, everyday words.
- 4 multiple-choice questions, 3 options, `ok` = index of the right one (vary it). 3–4 key words with an example sentence and its meaning (`xt` with en + es).
- Translations: `en` and `es` are required; other languages optional.

## Format (stories/news/de.json)
```json
{ "v": "2026-12-11", "stories": [ {
  "id": "n-2026-12-11-a1", "date": "2026-12-11", "lv": "A1", "pal": "otto",
  "title": { "de": "…", "en": "…", "es": "…" },
  "s": [ { "de": "…", "tr": { "en": "…", "es": "…" } }, { "de": "…", "tr": {…}, "p": 1 } ],
  "q": [ { "de": "…?", "tr": {…}, "o": [ { "de": "…", "tr": {…} }, … ], "ok": 0 } ],
  "kw": [ { "w": "der Fahrplan", "tr": { "en": "timetable", "es": "el horario" }, "ex": "…", "xt": { "en": "…", "es": "…" } } ],
  "src": [ { "n": "ZDFheute", "u": "https://…" } ] } ] }
```
`pal`: bruno, fina, kiko, lula, ola, otto, pia, rosa, tomo, zuzu.

Always run `python3 tools/news_check.py` before publishing. It must print ✅ (it also sorts and keeps 60 days).
