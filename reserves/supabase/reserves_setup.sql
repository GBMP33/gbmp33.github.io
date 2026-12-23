-- =====================================================================
-- Réserves de chantier · GBMP · version 2 (plusieurs chantiers)
-- À lancer dans un NOUVEAU projet Supabase, réservé aux réserves.
-- NE PAS lancer dans le projet de l'outil de suivi du Treuil.
-- SQL Editor, New query, coller, Run. Peut être relancé sans risque.
-- AVANT DE LANCER : tout en bas, remplacez VOTRECODE par 6 chiffres
-- (le code de l'administrateur général).
-- =====================================================================
create extension if not exists pgcrypto with schema extensions;

do $$ begin
  if to_regclass('public.releves') is not null then
    raise exception 'Ce projet Supabase est celui de l''outil de suivi. Créez un nouveau projet pour les réserves.';
  end if;
end $$;

-- ---------- Tables ----------
create table if not exists public.chantiers (
  id uuid primary key default gen_random_uuid(),
  nom text not null check (length(trim(nom)) between 1 and 80),
  adresse text not null default '',
  lots jsonb not null default '{}',
  actif boolean not null default true,
  dernier_num int not null default 0,
  created_at timestamptz not null default now()
);
create unique index if not exists chantiers_nom on public.chantiers (lower(trim(nom)));

create table if not exists public.entreprises (
  id uuid primary key default gen_random_uuid(),
  chantier_id uuid not null references public.chantiers(id) on delete cascade,
  nom text not null check (length(trim(nom)) between 1 and 60),
  lots text[] not null default '{}',
  unique (id, chantier_id)
);
create unique index if not exists entreprises_nom on public.entreprises (chantier_id, lower(trim(nom)));

-- super : administrateur général ; admin : gère son chantier ; saisie : entreprise ; cons : lecture seule
create table if not exists public.comptes (
  id uuid primary key references auth.users on delete cascade,
  chantier_id uuid references public.chantiers(id) on delete cascade,
  entreprise_id uuid,
  nom text not null check (length(trim(nom)) between 1 and 60),
  role text not null check (role in ('super','admin','saisie','cons')),
  actif boolean not null default true,
  last_login timestamptz,
  created_at timestamptz not null default now(),
  foreign key (entreprise_id, chantier_id) references public.entreprises (id, chantier_id) on delete restrict,
  check ((role = 'super') = (chantier_id is null)),
  check (role <> 'saisie' or entreprise_id is not null)
);

-- Codes : jamais lisibles depuis l'application, seulement remplaçables
create table if not exists public.compte_secrets (
  id uuid primary key references public.comptes(id) on delete cascade,
  code_hash text not null,
  code_len int not null,
  secret text not null,
  failed int not null default 0,
  locked_until timestamptz
);

-- Code de création de chantier : une seule ligne, lue par l'administrateur général seulement
create table if not exists public.creation (
  un int primary key default 1 check (un = 1),
  code text not null
);

create table if not exists public.res_plans (
  id uuid primary key default gen_random_uuid(),
  chantier_id uuid not null references public.chantiers(id) on delete cascade,
  nom text not null,
  type text not null default 'etage' check (type in ('etage','facade','autre')),
  tour text not null default '',
  ordre int not null default 0,
  path text not null,
  w int not null check (w > 0),
  h int not null check (h > 0),
  created_at timestamptz not null default now(),
  unique (id, chantier_id)
);

create table if not exists public.reserves (
  id uuid primary key default gen_random_uuid(),
  chantier_id uuid not null references public.chantiers(id) on delete cascade,
  num int not null,
  plan_id uuid not null,
  x double precision not null check (x between 0 and 1),
  y double precision not null check (y between 0 and 1),
  description text not null check (length(trim(description)) between 1 and 2000),
  lieu text not null default '',
  entreprise_id uuid,
  entreprise_nom text,
  lot text,
  echeance date,
  statut text not null default 'ouverte' check (statut in ('ouverte','faite','levee')),
  photos text[] not null default '{}',
  photos_apres text[] not null default '{}',
  created_nom text,
  created_at timestamptz not null default now(),
  faite_at timestamptz,
  levee_at timestamptz,
  levee_nom text,
  unique (chantier_id, num),
  foreign key (plan_id, chantier_id) references public.res_plans (id, chantier_id),
  foreign key (entreprise_id, chantier_id) references public.entreprises (id, chantier_id) on delete set null (entreprise_id)
);
create index if not exists reserves_ent on public.reserves (entreprise_id);

create table if not exists public.reserve_histo (
  id bigint generated always as identity primary key,
  reserve_id uuid not null references public.reserves(id) on delete cascade,
  action text not null,
  texte text not null default '',
  nom text,
  at timestamptz not null default now()
);
create index if not exists reserve_histo_r on public.reserve_histo (reserve_id, at);

-- ---------- Droits ----------
create or replace function public.mon_compte() returns public.comptes
language sql stable security definer set search_path = public as
$$ select c.* from public.comptes c left join public.chantiers h on h.id = c.chantier_id
   where c.id = auth.uid() and c.actif and (c.role = 'super' or h.actif) $$;
create or replace function public.peut_lire(p_ch uuid) returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((select m.role = 'super' or m.chantier_id = p_ch from public.mon_compte() m), false) $$;
create or replace function public.est_admin(p_ch uuid) returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((select m.role = 'super' or (m.role = 'admin' and m.chantier_id = p_ch) from public.mon_compte() m), false) $$;
create or replace function public.est_super() returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((select m.role = 'super' from public.mon_compte() m), false) $$;
create or replace function public.voit_reserve(p_ch uuid, p_ent uuid) returns boolean
language sql stable security definer set search_path = public as
$$ select coalesce((select m.role = 'super' or (m.chantier_id = p_ch and (m.role in ('admin','cons') or m.entreprise_id = p_ent)) from public.mon_compte() m), false) $$;
create or replace function public.mon_nom() returns text
language sql stable security definer set search_path = public as
$$ select m.nom || coalesce(' (' || e.nom || ')', '') from public.mon_compte() m left join public.entreprises e on e.id = m.entreprise_id $$;

-- ---------- Comptes (fonctions internes) ----------
create or replace function public.x_compte(p_ch uuid, p_ent uuid, p_nom text, p_role text, p_pin text) returns uuid
language plpgsql security definer set search_path = public, extensions as
$$
declare uid uuid := gen_random_uuid(); em text; sec text := encode(extensions.gen_random_bytes(24), 'hex'); n int := case when p_role = 'super' then 6 else 4 end;
begin
  if p_pin !~ ('^[0-9]{' || n || '}$') then raise exception 'Le code doit comporter % chiffres.', n; end if;
  if coalesce(trim(p_nom), '') = '' then raise exception 'Nom obligatoire.'; end if;
  em := 'c-' || replace(uid::text, '-', '') || '@comptes.reserves-gbmp.fr';
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at, confirmation_token, recovery_token, email_change_token_new, email_change)
  values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated', em, extensions.crypt(sec, extensions.gen_salt('bf')), now(),
    '{"provider":"email","providers":["email"]}', '{}', now(), now(), '', '', '', '');
  insert into auth.identities (id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at)
  values (gen_random_uuid(), uid, jsonb_build_object('sub', uid::text, 'email', em, 'email_verified', true), 'email', uid::text, now(), now(), now());
  insert into public.comptes (id, chantier_id, entreprise_id, nom, role) values (uid, p_ch, p_ent, trim(p_nom), p_role);
  insert into public.compte_secrets (id, code_hash, code_len, secret) values (uid, extensions.crypt(p_pin, extensions.gen_salt('bf')), n, sec);
  return uid;
end $$;
-- 10 caractères sans 0/O/1/I/L, tirés par un générateur cryptographique
create or replace function public.x_nouveau_code() returns text
language plpgsql volatile security definer set search_path = public, extensions as
$$ declare a text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789AB'; b bytea := extensions.gen_random_bytes(10); r text := ''; begin
  for i in 0..9 loop r := r || substr(a, (get_byte(b, i) % 32) + 1, 1); end loop; return r; end $$;

-- ---------- Menu des chantiers et connexion (avant d'être connecté) ----------
create or replace function public.liste_chantiers() returns table (id uuid, nom text, adresse text)
language sql stable security definer set search_path = public as
$$ select h.id, h.nom, h.adresse from public.chantiers h where h.actif order by h.nom $$;
-- p_ch vide : administrateur général
create or replace function public.liste_comptes(p_ch uuid) returns table (id uuid, nom text, entreprise text, code_len int)
language sql stable security definer set search_path = public as
$$ select c.id, c.nom, e.nom, s.code_len from public.comptes c join public.compte_secrets s on s.id = c.id
   left join public.entreprises e on e.id = c.entreprise_id left join public.chantiers h on h.id = c.chantier_id
   where c.actif and c.chantier_id is not distinct from p_ch and (p_ch is null or h.actif) order by e.nom nulls first, c.nom $$;

-- 5 codes faux : blocage 15 min ; 10 codes faux : blocage 24 h.
create or replace function public.pin_login(p_id uuid, p_pin text) returns json
language plpgsql security definer set search_path = public, extensions as
$$
declare s public.compte_secrets%rowtype; ok boolean; n int;
begin
  select true into ok from public.comptes c left join public.chantiers h on h.id = c.chantier_id where c.id = p_id and c.actif and (c.role = 'super' or h.actif);
  select * into s from public.compte_secrets where id = p_id for update;
  if ok is null or s.id is null then return json_build_object('ok', false, 'msg', 'Compte inconnu ou désactivé.'); end if;
  if s.locked_until > now() then return json_build_object('ok', false, 'msg', 'Trop d''essais : accès bloqué jusqu''à ' || to_char(s.locked_until at time zone 'Europe/Paris', 'HH24:MI') || '.'); end if;
  if p_pin is null or s.code_hash <> extensions.crypt(p_pin, s.code_hash) then
    n := s.failed + 1;
    update public.compte_secrets set failed = n, locked_until = case when n >= 10 then now() + interval '24 hours' when n >= 5 then now() + interval '15 minutes' end where id = p_id;
    return json_build_object('ok', false, 'msg', case when n >= 5 then 'Code incorrect. Accès bloqué temporairement.' else 'Code incorrect (' || (5 - n) || ' essai(s) avant blocage).' end);
  end if;
  update public.compte_secrets set failed = 0, locked_until = null where id = p_id;
  update public.comptes set last_login = now() where id = p_id;
  return json_build_object('ok', true, 'email', (select email from auth.users where id = p_id), 'password', s.secret);
end $$;

-- ---------- Création d'un chantier avec le code à usage unique ----------
create or replace function public.creer_chantier(p_code text, p_nom text, p_adresse text, p_entreprise text, p_compte text, p_pin text, p_lots jsonb default '{}') returns uuid
language plpgsql security definer set search_path = public as
$$
declare c text; h uuid; e uuid;
begin
  select code into c from public.creation where un = 1 for update;
  if c is null or upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g')) <> c then
    perform pg_sleep(1); raise exception 'Code de création incorrect ou déjà utilisé.';
  end if;
  if exists (select 1 from public.chantiers where lower(trim(nom)) = lower(trim(p_nom))) then raise exception 'Un chantier porte déjà ce nom.'; end if;
  insert into public.chantiers (nom, adresse, lots) values (trim(p_nom), coalesce(trim(p_adresse), ''), coalesce(p_lots, '{}')) returning id into h;
  insert into public.entreprises (chantier_id, nom) values (h, trim(p_entreprise)) returning id into e;
  perform public.x_compte(h, e, p_compte, 'admin', p_pin);
  update public.creation set code = public.x_nouveau_code() where un = 1;
  return h;
end $$;
create or replace function public.code_creation(p_renouveler boolean default false) returns text
language plpgsql security definer set search_path = public as
$$ begin
  if not public.est_super() then raise exception 'Réservé à l''administrateur général.'; end if;
  if p_renouveler then update public.creation set code = public.x_nouveau_code() where un = 1; end if;
  return (select code from public.creation where un = 1);
end $$;
create or replace function public.chantier_actif(p_ch uuid, p_actif boolean) returns void
language plpgsql security definer set search_path = public as
$$ begin
  if not public.est_super() then raise exception 'Réservé à l''administrateur général.'; end if;
  update public.chantiers set actif = p_actif where id = p_ch;
end $$;

-- ---------- Gestion des comptes d'un chantier (son administrateur) ----------
create or replace function public.creer_compte(p_ch uuid, p_ent uuid, p_nom text, p_role text, p_pin text) returns uuid
language plpgsql security definer set search_path = public as
$$ begin
  if not public.est_admin(p_ch) then raise exception 'Réservé à l''administrateur du chantier.'; end if;
  if p_role is null or p_role not in ('admin','saisie','cons') then raise exception 'Rôle invalide.'; end if;
  if p_ch is null then raise exception 'Chantier manquant.'; end if;
  return public.x_compte(p_ch, p_ent, p_nom, p_role, p_pin);
end $$;
create or replace function public.modifier_compte(p_id uuid, p_ent uuid, p_nom text, p_role text, p_actif boolean, p_pin text default null) returns void
language plpgsql security definer set search_path = public, extensions as
$$
declare c public.comptes%rowtype; n int;
begin
  select * into c from public.comptes where id = p_id;
  if c.id is null or not public.est_admin(c.chantier_id) then raise exception 'Compte introuvable ou non autorisé.'; end if;
  if c.role = 'super' then p_role := 'super'; p_actif := true; p_ent := null;
  elsif p_role is null or p_role not in ('admin','saisie','cons') then raise exception 'Rôle invalide.'; end if;
  if p_id = auth.uid() and (p_role <> c.role or not p_actif) then raise exception 'Vous ne pouvez pas retirer vos propres droits.'; end if;
  update public.comptes set entreprise_id = p_ent, nom = trim(p_nom), role = p_role, actif = p_actif where id = p_id;
  if coalesce(p_pin, '') <> '' then
    n := case when c.role = 'super' then 6 else 4 end;
    if p_pin !~ ('^[0-9]{' || n || '}$') then raise exception 'Le code doit comporter % chiffres.', n; end if;
    update public.compte_secrets set code_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')), failed = 0, locked_until = null where id = p_id;
  end if;
  if p_id <> auth.uid() and (not p_actif or coalesce(p_pin, '') <> '') then
    begin delete from auth.sessions where user_id = p_id; exception when others then null; end;
  end if;
end $$;
create or replace function public.supprimer_compte(p_id uuid) returns void
language plpgsql security definer set search_path = public as
$$
declare c public.comptes%rowtype;
begin
  select * into c from public.comptes where id = p_id;
  if c.id is null or c.role = 'super' or not public.est_admin(c.chantier_id) then raise exception 'Compte introuvable ou non autorisé.'; end if;
  if p_id = auth.uid() then raise exception 'Vous ne pouvez pas supprimer votre propre compte.'; end if;
  delete from auth.users where id = p_id;
end $$;

-- ---------- Création d'une réserve : numéro propre au chantier, jamais réutilisé ----------
create or replace function public.reserves_bi() returns trigger
language plpgsql security definer set search_path = public as
$$ begin
  if not public.est_admin(new.chantier_id) then raise exception 'Réservé à l''administrateur du chantier.'; end if;
  update public.chantiers set dernier_num = dernier_num + 1 where id = new.chantier_id returning dernier_num into new.num;
  new.statut := 'ouverte'; new.photos_apres := '{}';
  new.faite_at := null; new.levee_at := null; new.levee_nom := null;
  new.created_at := now(); new.created_nom := public.mon_nom();
  new.entreprise_nom := (select nom from public.entreprises where id = new.entreprise_id and chantier_id = new.chantier_id);
  return new;
end $$;
drop trigger if exists reserves_bi on public.reserves;
create trigger reserves_bi before insert on public.reserves for each row execute function public.reserves_bi();
create or replace function public.reserves_ai() returns trigger
language plpgsql security definer set search_path = public as
$$ begin insert into public.reserve_histo (reserve_id, action, nom) values (new.id, 'création', new.created_nom); return new; end $$;
drop trigger if exists reserves_ai on public.reserves;
create trigger reserves_ai after insert on public.reserves for each row execute function public.reserves_ai();

create or replace function public.reserve_modifier(p_id uuid, p jsonb) returns void
language plpgsql security definer set search_path = public as
$$
declare r public.reserves%rowtype; e uuid := nullif(p->>'entreprise_id','')::uuid; en text;
begin
  select * into r from public.reserves where id = p_id for update;
  if r.id is null or not public.est_admin(r.chantier_id) then raise exception 'Réserve introuvable ou non autorisée.'; end if;
  en := (select nom from public.entreprises where id = e and chantier_id = r.chantier_id);
  update public.reserves set description = p->>'description', lieu = coalesce(p->>'lieu',''),
    entreprise_id = e, entreprise_nom = en, lot = nullif(p->>'lot',''), echeance = nullif(p->>'echeance','')::date,
    photos = array(select jsonb_array_elements_text(p->'photos')), x = (p->>'x')::float8, y = (p->>'y')::float8
  where id = p_id;
  insert into public.reserve_histo (reserve_id, action, texte, nom)
  values (p_id, 'modification', case when r.entreprise_id is distinct from e then 'Entreprise : ' || coalesce(en, 'à attribuer') else '' end, public.mon_nom());
end $$;

-- faite / annuler / commenter : l'entreprise concernée ou l'administrateur ; lever / rouvrir : l'administrateur
create or replace function public.reserve_action(p_id uuid, p_action text, p_texte text default '', p_photos text[] default '{}') returns void
language plpgsql security definer set search_path = public as
$$
declare r public.reserves%rowtype; adm boolean; m public.comptes; ph text; t text := left(trim(coalesce(p_texte,'')), 1000); n text := public.mon_nom();
begin
  select * into r from public.reserves where id = p_id for update;
  m := public.mon_compte(); adm := r.id is not null and public.est_admin(r.chantier_id);
  if not adm and (r.id is null or m.role is distinct from 'saisie' or m.chantier_id <> r.chantier_id or m.entreprise_id is distinct from r.entreprise_id) then
    raise exception 'Réserve introuvable ou non autorisée.';
  end if;
  foreach ph in array coalesce(p_photos, '{}') loop
    if ph not like r.chantier_id::text || '/photos/' || p_id::text || '/%' then raise exception 'Photo refusée.'; end if;
  end loop;
  if p_action = 'faite' and r.statut = 'ouverte' then
    update public.reserves set statut = 'faite', faite_at = now() where id = p_id;
  elsif p_action = 'annuler' and r.statut = 'faite' then
    update public.reserves set statut = 'ouverte', faite_at = null where id = p_id;
  elsif p_action = 'lever' and adm and r.statut <> 'levee' then
    update public.reserves set statut = 'levee', levee_at = now(), levee_nom = n where id = p_id;
  elsif p_action = 'rouvrir' and adm and r.statut <> 'ouverte' then
    if t = '' then raise exception 'Indiquez le motif.'; end if;
    update public.reserves set statut = 'ouverte', faite_at = null, levee_at = null, levee_nom = null where id = p_id;
  elsif p_action = 'commenter' and (t <> '' or cardinality(p_photos) > 0) then null;
  else raise exception 'Action impossible : la réserve a peut-être changé d''état entre-temps.';
  end if;
  update public.reserves set photos_apres = photos_apres || coalesce(p_photos, '{}') where id = p_id;
  insert into public.reserve_histo (reserve_id, action, texte, nom) values (p_id, p_action, t, n);
end $$;

-- ---------- Qui peut appeler quoi ----------
do $g$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('mon_compte','peut_lire','est_admin','est_super','voit_reserve','mon_nom','x_compte','x_nouveau_code','liste_chantiers','liste_comptes','pin_login','creer_chantier','code_creation','chantier_actif','creer_compte','modifier_compte','supprimer_compte','reserves_bi','reserves_ai','reserve_modifier','reserve_action')
  loop execute format('revoke all on function %s from public, anon, authenticated', f); end loop;
end $g$;
grant execute on function public.liste_chantiers(), public.liste_comptes(uuid), public.pin_login(uuid, text), public.creer_chantier(text, text, text, text, text, text, jsonb) to anon, authenticated;
grant execute on function public.mon_compte(), public.peut_lire(uuid), public.est_admin(uuid), public.est_super(), public.voit_reserve(uuid, uuid), public.mon_nom(),
  public.code_creation(boolean), public.chantier_actif(uuid, boolean), public.creer_compte(uuid, uuid, text, text, text), public.modifier_compte(uuid, uuid, text, text, boolean, text),
  public.supprimer_compte(uuid), public.reserve_modifier(uuid, jsonb), public.reserve_action(uuid, text, text, text[]) to authenticated;

-- ---------- Règles d'accès : chaque chantier est étanche ----------
do $t$ declare t text; begin
  foreach t in array array['chantiers','entreprises','comptes','compte_secrets','creation','res_plans','reserves','reserve_histo'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $t$;
grant select on public.chantiers, public.comptes, public.reserve_histo to authenticated;
grant update (nom, adresse, lots) on public.chantiers to authenticated;
grant select, insert, update, delete on public.entreprises, public.res_plans to authenticated;
grant select, insert, delete on public.reserves to authenticated;

drop policy if exists p_ch_read on public.chantiers;
create policy p_ch_read on public.chantiers for select to authenticated using (public.peut_lire(id));
drop policy if exists p_ch_upd on public.chantiers;
create policy p_ch_upd on public.chantiers for update to authenticated using (public.est_admin(id)) with check (public.est_admin(id));
drop policy if exists p_en_read on public.entreprises;
create policy p_en_read on public.entreprises for select to authenticated using (public.peut_lire(chantier_id));
drop policy if exists p_en_admin on public.entreprises;
create policy p_en_admin on public.entreprises for all to authenticated using (public.est_admin(chantier_id)) with check (public.est_admin(chantier_id));
drop policy if exists p_co_read on public.comptes;
create policy p_co_read on public.comptes for select to authenticated using (id = auth.uid() or public.est_admin(chantier_id));
drop policy if exists p_rp_read on public.res_plans;
create policy p_rp_read on public.res_plans for select to authenticated using (public.peut_lire(chantier_id));
drop policy if exists p_rp_admin on public.res_plans;
create policy p_rp_admin on public.res_plans for all to authenticated using (public.est_admin(chantier_id)) with check (public.est_admin(chantier_id));
drop policy if exists p_rs_read on public.reserves;
create policy p_rs_read on public.reserves for select to authenticated using (public.voit_reserve(chantier_id, entreprise_id));
drop policy if exists p_rs_insert on public.reserves;
create policy p_rs_insert on public.reserves for insert to authenticated with check (public.est_admin(chantier_id));
drop policy if exists p_rs_delete on public.reserves;
create policy p_rs_delete on public.reserves for delete to authenticated using (public.est_admin(chantier_id));
drop policy if exists p_rh_read on public.reserve_histo;
create policy p_rh_read on public.reserve_histo for select to authenticated using (exists (select 1 from public.reserves r where r.id = reserve_id));

-- ---------- Fichiers privés : <chantier>/plans/... et <chantier>/photos/<réserve>/... ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('reserves', 'reserves', false, 10485760, array['image/jpeg','image/png','image/webp']) on conflict (id) do nothing;
drop policy if exists p_resf_read on storage.objects;
create policy p_resf_read on storage.objects for select to authenticated using (bucket_id = 'reserves' and (
  exists (select 1 from public.chantiers c where c.id::text = split_part(name, '/', 1) and (public.est_admin(c.id) or split_part(name, '/', 2) = 'plans'))
  or exists (select 1 from public.reserves r where r.id::text = split_part(name, '/', 3) and r.chantier_id::text = split_part(name, '/', 1))));
drop policy if exists p_resf_insert on storage.objects;
create policy p_resf_insert on storage.objects for insert to authenticated with check (bucket_id = 'reserves' and (
  exists (select 1 from public.chantiers c where c.id::text = split_part(name, '/', 1) and public.est_admin(c.id))
  or (split_part(name, '/', 2) = 'photos' and (select m.role from public.mon_compte() m) = 'saisie'
      and exists (select 1 from public.reserves r where r.id::text = split_part(name, '/', 3) and r.chantier_id::text = split_part(name, '/', 1)))));
drop policy if exists p_resf_delete on storage.objects;
create policy p_resf_delete on storage.objects for delete to authenticated using (bucket_id = 'reserves'
  and exists (select 1 from public.chantiers c where c.id::text = split_part(name, '/', 1) and public.est_admin(c.id)));

-- ---------- Mise à jour en direct ----------
do $r$ declare t text; begin
  foreach t in array array['reserves','res_plans'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $r$;

-- =====================================================================
-- Administrateur général : remplacez VOTRECODE par 6 chiffres
-- =====================================================================
do $$ begin
  insert into public.creation (code) values (public.x_nouveau_code()) on conflict do nothing;
  if not exists (select 1 from public.comptes where role = 'super') then
    perform public.x_compte(null, null, 'Administrateur général', 'super', 'VOTRECODE');   -- ← VOTRE CODE (6 chiffres)
  end if;
end $$;

-- Affiche le premier code de création de chantier (à garder pour vous).
select 'Installation OK' as resultat, code as code_creation_chantier from public.creation;
