-- « Notre Avent » : calendrier de l'Avent à deux (site Notre_Avent).
-- Chaque jour, l'un des deux prépare un cadeau pour l'autre (photo, mot doux, verset) ; on alterne.
-- Le cadeau d'un jour n'est visible par l'autre qu'à partir de ce jour-là (heure de Paris).
-- Tout passe par des fonctions : aucune lecture directe des tables.
-- À coller dans Supabase : SQL Editor → New query → Run.

create table if not exists public.duos (
  id uuid primary key default gen_random_uuid(),
  name text not null default 'Notre Avent',
  start_day date not null,
  end_day date not null,
  invite_code text not null unique default encode(extensions.gen_random_bytes(9), 'hex'),
  created_at timestamptz not null default now()
);
create table if not exists public.duo_members (
  duo_id uuid not null references public.duos on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  slot smallint not null check (slot in (1, 2)),
  name text not null,
  primary key (duo_id, user_id),
  unique (duo_id, slot)
);
create table if not exists public.duo_gifts (
  duo_id uuid not null references public.duos on delete cascade,
  day date not null,
  author_id uuid not null references auth.users on delete cascade,
  photo_path text not null default '',
  message text not null default '',
  verse text not null default '',
  verse_ref text not null default '',
  opened_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (duo_id, day)
);
alter table public.duos enable row level security;
alter table public.duo_members enable row level security;
alter table public.duo_gifts enable row level security;

-- Qui prépare le cadeau du jour d ? Le n° 1 commence, puis on alterne.
create or replace function public.duo_slot_for(p_duo uuid, d date) returns smallint
language sql stable security definer set search_path = public as $$
  select (1 + ((d - start_day) % 2))::smallint from duos where id = p_duo
$$;
create or replace function public.duo_my_slot(p_duo uuid) returns smallint
language sql stable security definer set search_path = public as $$
  select slot from duo_members where duo_id = p_duo and user_id = auth.uid()
$$;

-- Mon calendrier : tout ce qu'il faut à la page, en un appel.
create or replace function public.duo_mine() returns json
language plpgsql stable security definer set search_path = public as $$
declare dd duos; me duo_members; other duo_members; today date := public.paris_today();
begin
  if auth.uid() is null then return null; end if;
  select d.* into dd from duos d join duo_members m on m.duo_id = d.id where m.user_id = auth.uid()
   order by d.created_at desc limit 1;
  if dd.id is null then return null; end if;
  select * into me from duo_members where duo_id = dd.id and user_id = auth.uid();
  select * into other from duo_members where duo_id = dd.id and user_id <> auth.uid();
  return json_build_object(
    'id', dd.id, 'name', dd.name, 'start', dd.start_day, 'end', dd.end_day, 'today', today,
    'me', json_build_object('slot', me.slot, 'name', me.name),
    'partner', case when other.user_id is null then null else json_build_object('slot', other.slot, 'name', other.name) end,
    'invite', case when other.user_id is null then dd.invite_code end,
    'days', (select json_agg(x order by x.day) from (
      select g.d::date as day,
             public.duo_slot_for(dd.id, g.d::date) as author_slot,
             (public.duo_slot_for(dd.id, g.d::date) = me.slot) as mine,
             (gi.duo_id is not null and (gi.author_id = auth.uid() or g.d::date <= today)) as ready,
             -- le contenu : toujours pour l'auteur, pour l'autre seulement à partir du jour venu
             case when gi.duo_id is not null and (gi.author_id = auth.uid() or g.d::date <= today)
                  then json_build_object('photo', gi.photo_path, 'message', gi.message, 'verse', gi.verse,
                                         'verse_ref', gi.verse_ref, 'opened_at', gi.opened_at, 'updated_at', gi.updated_at)
             end as gift
        from generate_series(dd.start_day, dd.end_day, interval '1 day') g(d)
        left join duo_gifts gi on gi.duo_id = dd.id and gi.day = g.d::date
       -- l'autre ne sait pas à l'avance si un cadeau futur est déjà prêt
      ) x)
  );
end $$;

create or replace function public.duo_create(p_name text, p_start date, p_end date, p_me text) returns uuid
language plpgsql security definer set search_path = public as $$
declare did uuid;
begin
  if auth.uid() is null then raise exception 'Connectez-vous d''abord.'; end if;
  if p_end < p_start or p_end - p_start > 60 then raise exception 'Dates invalides.'; end if;
  insert into duos (name, start_day, end_day) values (coalesce(nullif(trim(p_name), ''), 'Notre Avent'), p_start, p_end)
  returning id into did;
  insert into duo_members (duo_id, user_id, slot, name)
  values (did, auth.uid(), 1, coalesce(nullif(trim(p_me), ''),
          (select username from accounts where user_id = auth.uid()), 'Moi'));
  return did;
end $$;

create or replace function public.duo_invite_info(p_code text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', d.name, 'from', (select name from duo_members where duo_id = d.id and slot = 1),
                           'full', (select count(*) from duo_members where duo_id = d.id) >= 2)
    from duos d where d.invite_code = trim(p_code)
$$;

create or replace function public._duo_join(p_code text, p_uid uuid, p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare did uuid;
begin
  select id into did from duos where invite_code = trim(p_code);
  if did is null then raise exception 'Lien d''invitation inconnu.'; end if;
  if exists (select 1 from duo_members where duo_id = did and user_id = p_uid) then return did; end if;
  if (select count(*) from duo_members where duo_id = did) >= 2 then raise exception 'Ce calendrier a déjà ses deux personnes.'; end if;
  insert into duo_members (duo_id, user_id, slot, name) values (did, p_uid, 2, p_name);
  return did;
end $$;

-- Nouvelle personne : crée son compte (prénom + mot de passe) et rejoint le calendrier.
create or replace function public.duo_signup(p_code text, p_name text, p_password text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare uid uuid := gen_random_uuid(); uname text := trim(p_name);
        mail text := 'u-' || replace(uid::text, '-', '') || '@cadeaux-de-noel.invalid';
begin
  if not exists (select 1 from duos where invite_code = trim(p_code)) then raise exception 'Lien d''invitation inconnu.'; end if;
  if (select count(*) from duo_members m join duos d on d.id = m.duo_id where d.invite_code = trim(p_code)) >= 2 then
    raise exception 'Ce calendrier a déjà ses deux personnes.'; end if;
  if length(uname) < 2 or length(uname) > 40 then raise exception 'Le prénom doit faire entre 2 et 40 caractères.'; end if;
  if length(p_password) < 6 then raise exception 'Le mot de passe doit faire au moins 6 caractères.'; end if;
  if exists (select 1 from accounts where lower(username) = lower(uname)) then
    raise exception 'Ce prénom est déjà utilisé. Si c''est vous, connectez-vous ; sinon ajoutez une initiale.';
  end if;
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                          raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                          confirmation_token, recovery_token, email_change_token_new, email_change)
  values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated', mail,
          crypt(p_password, gen_salt('bf')), now(),
          '{"provider":"email","providers":["email"]}', json_build_object('name', uname),
          now(), now(), '', '', '', '');
  insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
  values (gen_random_uuid(), uid, uid::text, json_build_object('sub', uid::text, 'email', mail, 'email_verified', true),
          'email', now(), now(), now());
  insert into accounts (user_id, username, email) values (uid, uname, mail);
  perform public._duo_join(p_code, uid, uname);
  return mail;
end $$;

-- Compte existant (connecté) : rejoindre avec le lien.
create or replace function public.duo_join(p_code text) returns uuid
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Connectez-vous d''abord.'; end if;
  return public._duo_join(p_code, auth.uid(), coalesce((select username from accounts where user_id = auth.uid()), 'Moi'));
end $$;

create or replace function public.duo_save(p_duo uuid, p_day date, p_photo text, p_message text, p_verse text, p_verse_ref text)
returns void language plpgsql security definer set search_path = public as $$
declare dd duos;
begin
  select * into dd from duos where id = p_duo;
  if dd.id is null or public.duo_my_slot(p_duo) is null then raise exception 'Calendrier introuvable.'; end if;
  if p_day < dd.start_day or p_day > dd.end_day then raise exception 'Ce jour ne fait pas partie du calendrier.'; end if;
  if public.duo_slot_for(p_duo, p_day) <> public.duo_my_slot(p_duo) then raise exception 'Ce jour-là, c''est à l''autre de préparer le cadeau.'; end if;
  if coalesce(trim(p_message), '') = '' and coalesce(p_photo, '') = '' and coalesce(trim(p_verse), '') = '' then
    raise exception 'Ajoutez au moins une photo, un mot ou un verset.'; end if;
  if coalesce(p_photo, '') <> '' and p_photo !~ ('^' || p_duo::text || '/' || p_day::text || '/[0-9a-f-]{36}\.jpg$') then
    raise exception 'Photo invalide.'; end if;
  insert into duo_gifts (duo_id, day, author_id, photo_path, message, verse, verse_ref, updated_at)
  values (p_duo, p_day, auth.uid(), coalesce(p_photo, ''), left(coalesce(p_message, ''), 4000),
          left(coalesce(p_verse, ''), 2000), left(coalesce(p_verse_ref, ''), 120), now())
  on conflict (duo_id, day) do update set photo_path = excluded.photo_path, message = excluded.message,
    verse = excluded.verse, verse_ref = excluded.verse_ref, updated_at = now();
end $$;

-- Le destinataire ouvre son cadeau : l'auteur voit « ouvert à 8 h 12 ».
create or replace function public.duo_open(p_duo uuid, p_day date) returns void
language sql security definer set search_path = public as $$
  update duo_gifts set opened_at = now()
   where duo_id = p_duo and day = p_day and opened_at is null and author_id <> auth.uid()
     and p_day <= public.paris_today() and public.duo_my_slot(p_duo) is not null
$$;

-- Photos : espace privé « duo », chemin <calendrier>/<jour>/<aléatoire>.jpg.
insert into storage.buckets (id, name, public) values ('duo', 'duo', false) on conflict (id) do update set public = false;

create or replace function public.duo_file_ok(path text, for_write boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare did uuid; d date;
begin
  begin
    did := split_part(path, '/', 1)::uuid;
    d := split_part(path, '/', 2)::date;
  exception when others then return false;
  end;
  if public.duo_my_slot(did) is null then return false; end if;
  if for_write then
    return path ~ '^[0-9a-f-]{36}/\d{4}-\d{2}-\d{2}/[0-9a-f-]{36}\.jpg$' and public.duo_slot_for(did, d) = public.duo_my_slot(did);
  end if;
  return public.duo_slot_for(did, d) = public.duo_my_slot(did) or d <= public.paris_today();
end $$;

drop policy if exists "duo lecture" on storage.objects;
create policy "duo lecture" on storage.objects for select to authenticated
  using (bucket_id = 'duo' and public.duo_file_ok(name, false));
drop policy if exists "duo envoi" on storage.objects;
create policy "duo envoi" on storage.objects for insert to authenticated
  with check (bucket_id = 'duo' and public.duo_file_ok(name, true));
drop policy if exists "duo suppression" on storage.objects;
create policy "duo suppression" on storage.objects for delete to authenticated
  using (bucket_id = 'duo' and owner_id = auth.uid()::text);

revoke execute on function public.duo_slot_for(uuid, date), public.duo_my_slot(uuid), public.duo_mine(),
  public.duo_create(text, date, date, text), public.duo_invite_info(text), public._duo_join(text, uuid, text),
  public.duo_signup(text, text, text), public.duo_join(text), public.duo_save(uuid, date, text, text, text, text),
  public.duo_open(uuid, date), public.duo_file_ok(text, boolean) from public, anon;
grant execute on function public.duo_mine(), public.duo_create(text, date, date, text), public.duo_join(text),
  public.duo_save(uuid, date, text, text, text, text), public.duo_open(uuid, date), public.duo_invite_info(text),
  public.duo_file_ok(text, boolean), public.duo_slot_for(uuid, date), public.duo_my_slot(uuid) to authenticated;
grant execute on function public.duo_invite_info(text), public.duo_signup(text, text, text) to anon;
