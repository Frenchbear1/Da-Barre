# Da Barre accounts: one-time setup (Supabase)

The apps are ready; they only need a Supabase project to talk to. Until the two values in step 5 are filled
in, the Account section stays hidden on every platform.

## 1. Create the project
1. Go to https://supabase.com, sign in, **New project**.
2. Name it `Da Barre`, pick the region closest to you, and let it generate a database password
   (keep that password to yourself; the apps never use it).

## 2. Create the table
1. **SQL Editor › New query**.
2. Paste everything from [`supabase/schema.sql`](../supabase/schema.sql) and click **Run**.
   It makes one small table (`user_data`) where each person can only ever read and change their own rows.

## 3. Where sign-in may send people back to
**Authentication › URL Configuration**
- **Site URL:** `https://frenchbear1.github.io/Da-Barre/`
- **Redirect URLs**, add all three:
  - `http://127.0.0.1:53682/callback` (Windows app)
  - `pulse://auth-callback` (iPhone / iPad)
  - `https://frenchbear1.github.io/Da-Barre/**` (web app)

## 4. Sign-in methods (Authentication › Sign In / Providers)
**Email:** on. "Confirm email" can stay on (people get a link before their first sign-in).

**Google**
1. https://console.cloud.google.com › APIs & Services › **OAuth consent screen**: app name `Da Barre`,
   your email, publish it.
2. **Credentials › Create credentials › OAuth client ID › Web application**.
   Authorized redirect URI: `https://<your-project-ref>.supabase.co/auth/v1/callback`
   (Supabase shows this exact URL on its Google provider page).
3. Paste the **Client ID** and **Client secret** into Supabase's Google provider and turn it on.

**Apple**
- iPhone/iPad sign-in only needs this: in Supabase's Apple provider, **Client IDs** must include
  `com.davidlabarre.dabarre`. (The TestFlight build turns on "Sign in with Apple" for the app automatically.)
- For Apple sign-in on Windows/web as well:
  1. Apple Developer › Identifiers › **+ › Services IDs**, e.g. `com.davidlabarre.dabarre.web`,
     enable Sign in with Apple, domain `<your-project-ref>.supabase.co`,
     return URL `https://<your-project-ref>.supabase.co/auth/v1/callback`.
  2. Put that Services ID **first** in Client IDs: `com.davidlabarre.dabarre.web,com.davidlabarre.dabarre`.
  3. Keys › **+**, enable Sign in with Apple, download the `.p8`, and use Supabase's secret generator on the
     Apple provider page to make the **Secret Key**. Apple makes this expire every 6 months, so set a reminder.

## 5. Hook the apps up
**Project Settings › API**: copy the **Project URL** and the **publishable (anon) key**. Both are meant to be
public (they ship inside apps); the table's row-level security is what keeps data private. Send them over and
they go into:
- `js/cloud-config.js` (Windows + web)
- `ios/Pulse/Info.plist` › `DaBarreSupabaseURL` / `DaBarreSupabaseKey` (iPhone, iPad)

Never send the **service_role** / secret key or the database password; the apps don't need them.

## What syncs
Playlists and folders (matched by song title + artist), likes, play counts, last played, settings,
the Freesound key, and what's playing (with "Continue here" on your other devices). Song files never
leave your devices. Each person's data is a couple of small rows, so 100k people fit comfortably in
Supabase's Pro plan.
