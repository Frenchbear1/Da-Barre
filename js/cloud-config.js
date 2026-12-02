// Da Barre account service (Supabase). These two values are public by design: they only let the app talk to
// the project, and the database's row-level security keeps every person's data to themselves.
// Paste them from Supabase › Project Settings › API (Project URL, and the publishable / anon key).
export const SUPABASE_URL = 'https://cmtecdjivaqfcfspfkhq.supabase.co';
export const SUPABASE_KEY = 'sb_publishable_c04NN1azLqTGrfXmISYfAA_kz2PovzG';
// Where Google / Apple sign-in sends you back to on Windows (add this in Supabase › Authentication › URL Configuration).
export const LOOPBACK = 'http://127.0.0.1:53682/callback';
