-- « Notre Avent » : le chemin des villages. Chaque village est un grand sujet de discussion ;
-- on le marque « traversé » et on y écrit « notre chemin commun ». Les deux liens du duo voient et écrivent.
-- À coller dans Supabase : SQL Editor → New query → Run.

create table if not exists public.duo_villages (
  duo_id uuid not null references public.duos on delete cascade,
  idx smallint not null check (idx between 0 and 40),
  done boolean not null default false,
  common text not null default '',
  updated_at timestamptz not null default now(),
  primary key (duo_id, idx)
);
alter table public.duo_villages enable row level security;

create or replace function public.duo_villages(p_key text) returns json
language plpgsql stable security definer set search_path = public as $$
declare me duo_links;
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then return null; end if;
  return coalesce((select json_agg(json_build_object('idx', v.idx, 'done', v.done, 'common', v.common, 'updated_at', v.updated_at) order by v.idx)
                     from duo_villages v where v.duo_id = me.duo_id), '[]'::json);
end $$;

create or replace function public.duo_village_put(p_key text, p_idx int, p_done boolean, p_common text) returns void
language plpgsql security definer set search_path = public as $$
declare me duo_links;
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then raise exception 'Lien inconnu.'; end if;
  if p_idx not between 0 and 40 then raise exception 'Village inconnu.'; end if;
  insert into duo_villages (duo_id, idx, done, common, updated_at)
  values (me.duo_id, p_idx, coalesce(p_done, false), left(coalesce(p_common, ''), 6000), now())
  on conflict (duo_id, idx) do update set done = excluded.done, common = excluded.common, updated_at = now();
end $$;

-- Les deux premiers villages (les projets, la famille) sont déjà traversés.
insert into duo_villages (duo_id, idx, done) select id, i, true from duos, generate_series(0, 1) i
on conflict (duo_id, idx) do nothing;

revoke execute on function public.duo_villages(text), public.duo_village_put(text, int, boolean, text) from public;
grant execute on function public.duo_villages(text), public.duo_village_put(text, int, boolean, text) to anon, authenticated;
