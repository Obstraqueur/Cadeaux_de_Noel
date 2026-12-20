-- « Notre Avent », fin du calendrier :
--  • jours de défi : un passage biblique + un défi (mise en pratique), sans photo (colonne challenge) ;
--  • le 24 (dernier jour), on s'offre tous les deux : 24 raisons chacun (cachées à l'autre jusqu'au 24)
--    et un album commun photos / vidéos du repas de famille (espace de stockage « duo-media »).
-- À coller dans Supabase : SQL Editor → New query → Run.

alter table public.duo_presents add column if not exists challenge text not null default '';
alter table public.duos add column if not exists media_token text not null default encode(extensions.gen_random_bytes(16), 'hex');

create table if not exists public.duo_reasons (
  duo_id uuid not null references public.duos on delete cascade,
  slot smallint not null check (slot in (1, 2)),
  reasons text[] not null default '{}',
  updated_at timestamptz not null default now(),
  primary key (duo_id, slot)
);
create table if not exists public.duo_media (
  id bigint generated always as identity primary key,
  duo_id uuid not null references public.duos on delete cascade,
  slot smallint not null,
  path text not null unique,
  kind text not null check (kind in ('image', 'video')),
  created_at timestamptz not null default now()
);
alter table public.duo_reasons enable row level security;
alter table public.duo_media enable row level security;

-- Espace des photos / vidéos : lecture par lien (nom impossible à deviner), envoi seulement dans le
-- dossier secret d'un calendrier (connu de ceux qui ont un lien personnel).
insert into storage.buckets (id, name, public, file_size_limit)
values ('duo-media', 'duo-media', true, 52428800)
on conflict (id) do update set public = true, file_size_limit = 52428800;

create or replace function public.duo_media_ok(path text) returns boolean
language sql stable security definer set search_path = public as $$
  select path ~ '^[0-9a-f]{32}/[0-9a-f-]{36}\.(jpg|mp4|mov|webm|m4v)$'
     and exists (select 1 from duos where media_token = split_part(path, '/', 1))
$$;
drop policy if exists "duo media envoi" on storage.objects;
create policy "duo media envoi" on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'duo-media' and public.duo_media_ok(name));

-- Page : on ajoute le défi, et pour le dernier jour les raisons et l'album.
create or replace function public.duo_page(p_key text) returns json
language plpgsql stable security definer set search_path = public as $$
declare me duo_links; other duo_links; dd duos; today date := public.paris_today(); mine_r duo_reasons; their_r duo_reasons;
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then return null; end if;
  select * into dd from duos where id = me.duo_id;
  select * into other from duo_links where duo_id = me.duo_id and slot <> me.slot;
  select * into mine_r from duo_reasons where duo_id = me.duo_id and slot = me.slot;
  select * into their_r from duo_reasons where duo_id = me.duo_id and slot <> me.slot;
  return json_build_object(
    'name', dd.name, 'start', dd.start_day, 'end', dd.end_day, 'today', today, 'media_token', dd.media_token,
    'me', json_build_object('slot', me.slot, 'name', me.name),
    'partner', json_build_object('slot', other.slot, 'name', other.name),
    'days', (select json_agg(x order by x.day) from (
      select g.d::date as day,
             (1 + ((g.d::date - dd.start_day) % 2))::smallint as author_slot,
             ((1 + ((g.d::date - dd.start_day) % 2)) = me.slot) as mine,
             case when p.duo_id is not null and (p.author_slot = me.slot or g.d::date <= today)
                  then json_build_object('message', p.message, 'verse', p.verse, 'verse_ref', p.verse_ref,
                                         'challenge', p.challenge,
                                         'has_photo', p.photo <> '', 'thumb', p.thumb,
                                         'opened_at', p.opened_at, 'updated_at', p.updated_at)
             end as gift
        from generate_series(dd.start_day, dd.end_day, interval '1 day') g(d)
        left join duo_presents p on p.duo_id = dd.id and p.day = g.d::date) x),
    'reasons', json_build_object(
      'mine', coalesce(to_json(mine_r.reasons), '[]'::json),
      'theirs_count', coalesce((select count(*) from unnest(their_r.reasons) r where trim(r) <> ''), 0),
      'theirs', case when today >= dd.end_day then coalesce(to_json(their_r.reasons), '[]'::json) end),
    'media', coalesce((select json_agg(json_build_object('id', m.id, 'slot', m.slot, 'path', m.path, 'kind', m.kind) order by m.created_at)
                         from duo_media m where m.duo_id = me.duo_id), '[]'::json)
  );
end $$;

drop function if exists public.duo_put(text, date, text, text, text, text, text, boolean);
create or replace function public.duo_put(p_key text, p_day date, p_message text, p_verse text, p_verse_ref text,
                                          p_photo text, p_thumb text, p_keep_photo boolean, p_challenge text default '')
returns void language plpgsql security definer set search_path = public as $$
declare me duo_links; dd duos;
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then raise exception 'Lien inconnu.'; end if;
  select * into dd from duos where id = me.duo_id;
  if p_day < dd.start_day or p_day > dd.end_day then raise exception 'Ce jour ne fait pas partie du calendrier.'; end if;
  if (1 + ((p_day - dd.start_day) % 2)) <> me.slot then raise exception 'Ce jour-là, c''est à l''autre de préparer le cadeau.'; end if;
  if coalesce(p_photo, '') <> '' and (p_photo !~ '^data:image/jpeg;base64,' or length(p_photo) > 1500000) then raise exception 'Photo invalide ou trop lourde.'; end if;
  if coalesce(p_thumb, '') <> '' and (p_thumb !~ '^data:image/jpeg;base64,' or length(p_thumb) > 60000) then raise exception 'Vignette invalide.'; end if;
  insert into duo_presents (duo_id, day, author_slot, message, verse, verse_ref, challenge, photo, thumb, updated_at)
  values (me.duo_id, p_day, me.slot, left(coalesce(p_message, ''), 4000), left(coalesce(p_verse, ''), 2000),
          left(coalesce(p_verse_ref, ''), 120), left(coalesce(p_challenge, ''), 2000), coalesce(p_photo, ''), coalesce(p_thumb, ''), now())
  on conflict (duo_id, day) do update set
    message = excluded.message, verse = excluded.verse, verse_ref = excluded.verse_ref, challenge = excluded.challenge,
    photo = case when p_keep_photo then duo_presents.photo else excluded.photo end,
    thumb = case when p_keep_photo then duo_presents.thumb else excluded.thumb end,
    updated_at = now();
  if not exists (select 1 from duo_presents where duo_id = me.duo_id and day = p_day
                 and (message <> '' or verse <> '' or photo <> '' or challenge <> '')) then
    delete from duo_presents where duo_id = me.duo_id and day = p_day;
    raise exception 'Ajoutez au moins un passage, un défi, une photo ou un mot.';
  end if;
end $$;

create or replace function public.duo_put_reasons(p_key text, p_reasons text[]) returns void
language plpgsql security definer set search_path = public as $$
declare me duo_links;
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then raise exception 'Lien inconnu.'; end if;
  if coalesce(array_length(p_reasons, 1), 0) > 24 then raise exception '24 raisons au plus.'; end if;
  insert into duo_reasons (duo_id, slot, reasons, updated_at)
  values (me.duo_id, me.slot, array(select left(coalesce(r, ''), 400) from unnest(p_reasons) r), now())
  on conflict (duo_id, slot) do update set reasons = excluded.reasons, updated_at = now();
end $$;

create or replace function public.duo_add_media(p_key text, p_path text, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare me duo_links; tok text;
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then raise exception 'Lien inconnu.'; end if;
  select media_token into tok from duos where id = me.duo_id;
  if split_part(p_path, '/', 1) <> tok or not public.duo_media_ok(p_path) then raise exception 'Fichier invalide.'; end if;
  if p_kind not in ('image', 'video') then raise exception 'Type invalide.'; end if;
  insert into duo_media (duo_id, slot, path, kind) values (me.duo_id, me.slot, p_path, p_kind) on conflict (path) do nothing;
end $$;

create or replace function public.duo_del_media(p_key text, p_id bigint) returns text
language plpgsql security definer set search_path = public as $$
declare me duo_links; pth text;
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then raise exception 'Lien inconnu.'; end if;
  delete from duo_media where id = p_id and duo_id = me.duo_id and slot = me.slot returning path into pth;
  if pth is null then raise exception 'Tu ne peux retirer que tes propres photos.'; end if;
  return pth;
end $$;

revoke execute on function public.duo_page(text), public.duo_put(text, date, text, text, text, text, text, boolean, text),
  public.duo_put_reasons(text, text[]), public.duo_add_media(text, text, text), public.duo_del_media(text, bigint) from public;
grant execute on function public.duo_page(text), public.duo_put(text, date, text, text, text, text, text, boolean, text),
  public.duo_put_reasons(text, text[]), public.duo_add_media(text, text, text), public.duo_del_media(text, bigint) to anon, authenticated;
grant execute on function public.duo_media_ok(text) to anon, authenticated;
