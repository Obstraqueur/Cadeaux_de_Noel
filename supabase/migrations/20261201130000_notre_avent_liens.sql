-- « Notre Avent » sans connexion : chacun a son lien personnel (une clé secrète dans l'adresse).
-- Le lien fait office de compte : il dit qui on est, sans mot de passe.
-- Les photos sont rangées dans la base (réduites), servies seulement à ceux qui ont une clé du calendrier,
-- et le cadeau d'un jour reste caché à l'autre jusqu'à ce jour-là (heure de Paris).
-- À coller dans Supabase : SQL Editor → New query → Run.

create table if not exists public.duo_links (
  duo_id uuid not null references public.duos on delete cascade,
  slot smallint not null check (slot in (1, 2)),
  key text not null unique default encode(extensions.gen_random_bytes(12), 'hex'),
  name text not null default '',
  primary key (duo_id, slot)
);
create table if not exists public.duo_presents (
  duo_id uuid not null references public.duos on delete cascade,
  day date not null,
  author_slot smallint not null,
  message text not null default '',
  verse text not null default '',
  verse_ref text not null default '',
  photo text not null default '',      -- image réduite (data:image/jpeg;base64,…)
  thumb text not null default '',      -- vignette pour la grille
  opened_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (duo_id, day)
);
alter table public.duo_links enable row level security;
alter table public.duo_presents enable row level security;

create or replace function public._duo_key(p_key text) returns duo_links
language sql stable security definer set search_path = public as $$
  select * from duo_links where key = p_key
$$;

create or replace function public.duo_page(p_key text) returns json
language plpgsql stable security definer set search_path = public as $$
declare me duo_links; other duo_links; dd duos; today date := public.paris_today();
begin
  me := public._duo_key(p_key);
  if me.duo_id is null then return null; end if;
  select * into dd from duos where id = me.duo_id;
  select * into other from duo_links where duo_id = me.duo_id and slot <> me.slot;
  return json_build_object(
    'name', dd.name, 'start', dd.start_day, 'end', dd.end_day, 'today', today,
    'me', json_build_object('slot', me.slot, 'name', me.name),
    'partner', json_build_object('slot', other.slot, 'name', other.name),
    'days', (select json_agg(x order by x.day) from (
      select g.d::date as day,
             (1 + ((g.d::date - dd.start_day) % 2))::smallint as author_slot,
             ((1 + ((g.d::date - dd.start_day) % 2)) = me.slot) as mine,
             case when p.duo_id is not null and (p.author_slot = me.slot or g.d::date <= today)
                  then json_build_object('message', p.message, 'verse', p.verse, 'verse_ref', p.verse_ref,
                                         'has_photo', p.photo <> '', 'thumb', p.thumb,
                                         'opened_at', p.opened_at, 'updated_at', p.updated_at)
             end as gift
        from generate_series(dd.start_day, dd.end_day, interval '1 day') g(d)
        left join duo_presents p on p.duo_id = dd.id and p.day = g.d::date) x)
  );
end $$;

create or replace function public.duo_photo(p_key text, p_day date) returns text
language sql stable security definer set search_path = public as $$
  select p.photo from duo_presents p, duo_links me
   where me.key = p_key and p.duo_id = me.duo_id and p.day = p_day
     and (p.author_slot = me.slot or p_day <= public.paris_today())
$$;

create or replace function public.duo_set_name(p_key text, p_name text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if length(trim(coalesce(p_name, ''))) not between 1 and 40 then raise exception 'Le prénom doit faire entre 1 et 40 caractères.'; end if;
  update duo_links set name = trim(p_name) where key = p_key;
  if not found then raise exception 'Lien inconnu.'; end if;
end $$;

create or replace function public.duo_put(p_key text, p_day date, p_message text, p_verse text, p_verse_ref text,
                                          p_photo text, p_thumb text, p_keep_photo boolean)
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
  insert into duo_presents (duo_id, day, author_slot, message, verse, verse_ref, photo, thumb, updated_at)
  values (me.duo_id, p_day, me.slot, left(coalesce(p_message, ''), 4000), left(coalesce(p_verse, ''), 2000),
          left(coalesce(p_verse_ref, ''), 120), coalesce(p_photo, ''), coalesce(p_thumb, ''), now())
  on conflict (duo_id, day) do update set
    message = excluded.message, verse = excluded.verse, verse_ref = excluded.verse_ref,
    photo = case when p_keep_photo then duo_presents.photo else excluded.photo end,
    thumb = case when p_keep_photo then duo_presents.thumb else excluded.thumb end,
    updated_at = now();
  if not exists (select 1 from duo_presents where duo_id = me.duo_id and day = p_day
                 and (message <> '' or verse <> '' or photo <> '')) then
    delete from duo_presents where duo_id = me.duo_id and day = p_day;
    raise exception 'Ajoutez au moins une photo, un mot ou un verset.';
  end if;
end $$;

create or replace function public.duo_opened(p_key text, p_day date) returns void
language sql security definer set search_path = public as $$
  update duo_presents p set opened_at = now() from duo_links me
   where me.key = p_key and p.duo_id = me.duo_id and p.day = p_day
     and p.author_slot <> me.slot and p.opened_at is null and p_day <= public.paris_today()
$$;

revoke execute on function public._duo_key(text), public.duo_page(text), public.duo_photo(text, date),
  public.duo_set_name(text, text), public.duo_put(text, date, text, text, text, text, text, boolean),
  public.duo_opened(text, date) from public;
grant execute on function public.duo_page(text), public.duo_photo(text, date), public.duo_set_name(text, text),
  public.duo_put(text, date, text, text, text, text, text, boolean), public.duo_opened(text, date) to anon, authenticated;
