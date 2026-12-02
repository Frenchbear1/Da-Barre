-- Da Barre accounts: one small row per (user, key). Run once in Supabase › SQL Editor.
-- Keys used by the apps:
--   state       playlists & folders (by song title/artist), likes, play counts, settings  (merged per item, newest wins)
--   nowplaying  what's playing on which device, and where in the song (for "continue here")
create table if not exists public.user_data (
  user_id    uuid        not null references auth.users (id) on delete cascade,
  key        text        not null,
  value      jsonb       not null,
  device     text,
  updated_at timestamptz not null default now(),
  primary key (user_id, key)
);

alter table public.user_data enable row level security;
grant select, insert, update, delete on public.user_data to authenticated;

-- Each person can only ever see and change their own rows.
drop policy if exists "own rows" on public.user_data;
create policy "own rows" on public.user_data
  for all
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- Keep rows small (this is for lightweight data, never song files).
alter table public.user_data drop constraint if exists user_data_value_size;
alter table public.user_data add constraint user_data_value_size check (pg_column_size(value) < 2000000);

-- Remote control between your own devices: a private realtime channel per account ("user:<uid>").
drop policy if exists "own channel read" on realtime.messages;
drop policy if exists "own channel write" on realtime.messages;
create policy "own channel read" on realtime.messages for select to authenticated using (realtime.topic() = 'user:' || (select auth.uid())::text);
create policy "own channel write" on realtime.messages for insert to authenticated with check (realtime.topic() = 'user:' || (select auth.uid())::text);
