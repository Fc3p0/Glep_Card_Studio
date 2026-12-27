-- Glep access hardening (2026-12). Paste this whole file into Supabase dashboard -> SQL Editor -> New query -> Run.
-- Safe to run twice. Run it BEFORE re-running glep-catalog.sql, which uses the guard below.
--
-- 1. A limit on wrong codes (audit S1). Every place that checks a creator or admin code (the publish, feedback,
--    Card Master and game functions, and the Catalog) records each wrong guess here and refuses to check any code
--    once there have been too many:
--      * 10 wrong guesses from one address in 15 minutes, or
--      * 200 wrong guesses in total in 24 hours, from anywhere.
--    The second rule is the real lock: an address can be faked, the total can't. The catch is that someone hammering
--    the site could block real logins until the 24 hours pass. To clear it: delete from public.glep_code_failures;
-- 2. Permission flags instead of names (audit S2). Who may play online and who may read the feedback inbox is a
--    yes/no column on each creator, set here or in Table Editor. Renaming a creator no longer changes what they can do.

create table if not exists public.glep_code_failures (
  id   bigserial primary key,
  addr text not null,
  kind text not null,
  at   timestamptz not null default now()
);
create index if not exists glep_code_failures_addr_idx on public.glep_code_failures (addr, at);
create index if not exists glep_code_failures_at_idx on public.glep_code_failures (at);
alter table public.glep_code_failures enable row level security;
revoke all on public.glep_code_failures from public, anon, authenticated;

-- May this address try a code right now?
create or replace function public.glep_code_allowed(p_addr text) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select (select count(*) from public.glep_code_failures
           where addr = coalesce(nullif(btrim(p_addr), ''), 'unknown') and at > now() - interval '15 minutes') < 10
     and (select count(*) from public.glep_code_failures where at > now() - interval '24 hours') < 200
$$;

-- Record one wrong guess (and forget guesses older than two days).
create or replace function public.glep_code_failed(p_addr text, p_kind text) returns void
language sql volatile security definer set search_path = public, pg_temp as $$
  delete from public.glep_code_failures where at < now() - interval '2 days';
  insert into public.glep_code_failures (addr, kind)
  values (left(coalesce(nullif(btrim(p_addr), ''), 'unknown'), 100), left(coalesce(p_kind, '?'), 40));
$$;

-- Only the server functions (secret key) call these two directly; the Catalog reaches them inside its own functions.
revoke all on function public.glep_code_allowed(text), public.glep_code_failed(text, text) from public, anon, authenticated;
grant execute on function public.glep_code_allowed(text), public.glep_code_failed(text, text) to service_role;

-- Permission flags.
alter table public.glep_creator_codes add column if not exists can_play boolean not null default false;
alter table public.glep_creator_codes add column if not exists can_review_feedback boolean not null default false;
-- Starting values match today's name rules. Only set once, so later changes you make in Table Editor are kept.
do $$
begin
  if not exists (select 1 from public.glep_creator_codes where can_play or can_review_feedback) then
    update public.glep_creator_codes set can_play = true where creator_name in ('Billy', 'Francesca');
    update public.glep_creator_codes set can_review_feedback = true where creator_name = 'Francesca';
  end if;
end $$;

-- Game sessions no longer need the player to be named Billy or Francesca (the can_play flag decides).
alter table public.glep_beta_sessions drop constraint if exists glep_beta_sessions_creator_name_check;
