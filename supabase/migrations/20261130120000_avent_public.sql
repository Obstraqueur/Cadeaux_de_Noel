-- Page publique du calendrier de l'Avent (dépôt Calendrier_Avent) : lisible sans compte.
-- Seules les cases déjà ouvertes renvoient leur texte ; les autres ne donnent que la date
-- (et la couverture si elle est publiée avec le site).
create or replace function public.advent_public(p_family uuid) returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object(
           'day', a.day,
           'open', public.advent_is_open(p_family, a.day),
           'title', case when public.advent_is_open(p_family, a.day) then a.title else '' end,
           'text', case when public.advent_is_open(p_family, a.day) then a.text else '' end,
           'cover', case when a.cover_path like 'assets/%' then a.cover_path else '' end)
         order by a.day), '[]'::json)
    from advent_days a
   where a.family_id = p_family and extract(year from a.day) = public.current_season()
$$;
revoke execute on function public.advent_public(uuid) from public;
grant execute on function public.advent_public(uuid) to anon, authenticated;
