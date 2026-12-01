# 🧪 PonteTalk test environment

**Goal:** try every change on a test copy before real users see it.

| | Live (real users) | Test |
|---|---|---|
| Website | pontetalk.setzio.com | the **preview link** of each PR (Vercel), later also test.pontetalk.setzio.com |
| Database | Supabase project `urcqlknkfxnurxyhwvin` | Supabase project **pontetalk-test** |
| Banner | — | purple **🧪 TEST** bar at the top |

The app decides by itself: only `pontetalk.setzio.com` (and `yap-eosin.vercel.app`) use the live database. Every other address uses the test database, as soon as `TEST_DB` in `index.html` is filled in.

---

## One-time setup (about 15 minutes)

### 1. Create the test database (Supabase)
1. supabase.com → **New project**
2. Name: `pontetalk-test` · Region: **Central EU (Frankfurt)** · Plan: Free
3. Choose a database password and **save it** (password manager). You need it in step 3.

### 2. Send Claude two values from the test project (safe to share)
Test project → **Project Settings → API Keys**:
- **Project URL** (`https://xxxx.supabase.co`)
- **Publishable key** (`sb_publishable_…`)

These are public keys (the same kind is already in the app for the live site). Claude puts them into `TEST_DB` in `index.html`.

### 3. Give GitHub access to both databases (secrets: never paste these in chat)
For **each** project (live and test): click **Connect** (top of the dashboard) → **Session pooler** → copy the URI and replace `[YOUR-PASSWORD]` with that project's database password.

> Live database password forgotten? Project Settings → Database → **Reset database password**. The app itself doesn't use it (it uses the publishable key), so resetting is safe.

GitHub → repo **yap** → **Settings → Secrets and variables → Actions → New repository secret**:
- `PROD_DB_URL` = live URI (only ever **read** by the copy button)
- `TEST_DB_URL` = test URI

### 4. Sign-in settings in the test project
Test project → **Authentication**:
1. **URL Configuration** → Site URL: `https://pontetalk.setzio.com` · Redirect URLs: add
   `https://*-ydiaz72-6405s-projects.vercel.app/**` and `https://test.pontetalk.setzio.com/**`
2. **Emails → Templates**: copy the "Magic link" and "Confirm signup" templates from the live project (they contain the 6-digit `{{ .Token }}` code).
3. Optional, recommended: **Emails → SMTP settings**: copy the Resend settings from the live project. (Without it Supabase only sends a few emails per hour, enough for light testing.)

### 5. Copy the structure into the test database
GitHub → **Actions → "Test DB · copy structure from live" → Run workflow** → type `COPY` → Run.
It copies tables, functions, rules and storage buckets, **no user data**, then runs every file in `sql/`. Re-run it any time the test database gets messy.

---

## Every day

1. Claude opens a PR as usual.
2. **SQL in the PR?** GitHub applies it to the **test** database and runs the checks automatically, then posts ✅/❌ as a comment on the PR. No SQL editor needed for testing.
3. **Try it:** on the PR page, open the Vercel **preview link** ("Visit Preview"). You'll see the 🧪 TEST bar. Sign in with any email (e.g. `you+student1@gmail.com`; Gmail delivers `+anything` to your normal inbox).
4. Happy → "merge N" → run the SQL file in the **live** Supabase SQL Editor, exactly like today.

## Make yourself admin / tutor in the test database
Test project → SQL Editor (after signing in once on a preview link):
```sql
insert into admins(user_id) select id from auth.users where email = 'YOUR-EMAIL' on conflict do nothing;
update profiles set tutor_on = true where id = (select id from auth.users where email = 'YOUR-EMAIL');
```

## Good to know
- Preview links may ask you to log in to Vercel (Vercel's preview protection). That's fine for you. For a second test phone, either log in to Vercel there too or switch off Vercel → Project → Settings → **Deployment Protection** for previews.
- Audio clips (DTZ) and PonteShop files are not copied, so those parts are empty in test.
- The live database is never written by these tools: the copy button only reads it (read-only connection).
