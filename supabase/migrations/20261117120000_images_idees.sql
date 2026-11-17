-- Une image par idée (collée avec Ctrl+V ou choisie sur le téléphone).
-- Espace « idees » : chemin <famille>/<fichier au nom aléatoire>.jpg. Lecture par lien (nom
-- impossible à deviner), envoi par les membres de la famille, suppression par celui qui l'a envoyée.
-- À coller dans Supabase : SQL Editor → New query → Run.

insert into storage.buckets (id, name, public) values ('idees', 'idees', true) on conflict (id) do update set public = true;

create or replace function public.idea_file_ok(path text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare fam uuid;
begin
  begin fam := split_part(path, '/', 1)::uuid;
  exception when others then return false;
  end;
  return public.is_member(fam) and path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(jpg|png|webp)$';
end $$;

drop policy if exists "idees envoi" on storage.objects;
create policy "idees envoi" on storage.objects for insert to authenticated
  with check (bucket_id = 'idees' and public.idea_file_ok(name));
drop policy if exists "idees suppression" on storage.objects;
create policy "idees suppression" on storage.objects for delete to authenticated
  using (bucket_id = 'idees' and owner_id = auth.uid()::text);
