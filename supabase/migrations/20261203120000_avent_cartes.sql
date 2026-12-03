-- Calendrier de l'Avent : les vraies pages du livret (images), en français et en anglais.
-- Les pages sont publiées chiffrées avec la page Calendrier_Avent (une clé par jour) ;
-- la clé d'un jour n'est donnée qu'à partir de ce jour-là (heure de Paris) : on ne peut pas lire en avance.
-- À coller dans Supabase : SQL Editor → New query → Run. (Les clés s'ajoutent à part, elles ne sont pas publiées.)

create table if not exists public.advent_cards (
  lang text not null check (lang in ('fr', 'en')),
  day date not null,
  title text not null default '',
  cover text not null default '',
  pages smallint not null default 1,
  key text not null,
  primary key (lang, day)
);
alter table public.advent_cards enable row level security;

create or replace function public.advent_cards(p_lang text) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object(
           'day', c.day, 'open', c.day <= public.paris_today(), 'cover', c.cover, 'pages', c.pages,
           'title', case when c.day <= public.paris_today() then c.title else '' end,
           'key', case when c.day <= public.paris_today() then c.key end)
         order by c.day), '[]'::json)
    from advent_cards c
   where c.lang = p_lang and extract(year from c.day) = public.current_season()
$$;
revoke execute on function public.advent_cards(text) from public;
grant execute on function public.advent_cards(text) to anon, authenticated;
