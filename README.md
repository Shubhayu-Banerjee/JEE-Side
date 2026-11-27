# JEE Squad — Weekly Portal

A tiny four-person JEE accountability portal. Static frontend + Supabase database/RPC backend.

## Features
- Private code-based access; no public registration form.
- Shubhayu admin role; admin can publish/edit weekly agendas and generate/revoke member codes.
- Monday–Friday weeks with individually selectable active dates (days can be omitted).
- Three subjects per active day: JEE Maths, JEE Physics, JEE Chemistry.
- Daily self-reporting, editable submissions, team points, individual leaderboard and weekly history.
- 2 points per question. Team target = planned questions per person × 4 members × 2.

## 1. Create Supabase project
1. Create a free project at https://supabase.com.
2. In Authentication → Sign In / Providers, enable **Anonymous Sign-Ins**.
3. Open SQL Editor and run the complete `schema.sql`.
4. In Project Settings → API, copy the Project URL and the anon/publishable key.

## 2. Configure and publish the website
1. Open `index.html` locally, enter the Supabase Project URL and anon/publishable key on the setup screen.
2. The website saves these public settings in that browser's local storage.
3. Publish `index.html` using GitHub Pages (repository → Settings → Pages → Deploy from branch → main / root).
4. Visit the Pages URL from each device and enter the appropriate access code.

Never put a Supabase **service_role** key in the website. The anon/publishable key is designed to be public; database access is through security-definer RPC functions with role checks.

## 3. Admin access
The SQL creates one initial admin code:
`JEE-ADMIN-CHANGE-ME`

Log in once as Shubhayu. Then use Admin controls → Generate access code to create codes for the three friends. Share each privately. Codes are stored as SHA-256 hashes in the database; the raw generated code is shown only once.

For better security before sharing, change the initial admin code string in the final INSERT statement of `schema.sql` to a long unique value before running SQL. Alternatively, after setup, rotate it by inserting a new admin code hash in SQL and disabling the initial code:
```sql
insert into public.access_codes(display_name, role, code_hash)
values ('Shubhayu','admin',encode(digest('YOUR-NEW-LONG-SECRET-CODE','sha256'),'hex'));
update public.access_codes set active=false
where code_hash=encode(digest('JEE-ADMIN-CHANGE-ME','sha256'),'hex');
```
Do not share the admin code. Revoke a member code in the Admin controls if needed.

## Important notes
- The app uses Supabase anonymous auth to establish a browser session after code redemption. A member's browser remembers its session. If browser storage is cleared, enter the same still-active code again.
- Each access code is a bearer secret: anyone who has it can enter as that member. Share codes privately.
- Revoking a code prevents new sessions from redeeming it; already-issued sessions remain authenticated. For an immediate lockout, delete that member's profile row from `profiles` as well.
- This is a lightweight private group tool, not a high-security system. Anonymous auth is enabled, so apply Supabase rate limits and monitor usage.
- The agenda editor uses all three subjects on every active day. Set a target of 0 if you intentionally want no questions for a subject.
- The weekly team target is based on all planned questions × 4 members × 2 points. Actual team points count submitted questions × 2.
- A week is identified by its Monday date; the agenda may contain any subset of Monday–Friday dates.

## Free hosting
GitHub Pages is free for public repositories. Supabase's Free plan is suitable for a tiny, low-traffic project, subject to its current quotas and inactivity/pause policies. No paid domain is required; use the free `github.io` URL.
