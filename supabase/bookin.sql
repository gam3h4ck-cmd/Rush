-- =====================================================================
-- BOOK-IN · prenotazioni tavoli (stesso progetto Supabase di Rush)
-- Da incollare in Supabase → SQL Editor → Run (si può rilanciare senza problemi)
-- Usa le tabelle di Rush: orgs, org_admins, is_org_admin(), ensure_org()
-- Orari salvati in minuti dalla mezzanotte (es. 19:30 = 1170)
-- =====================================================================

-- ---------- Tabelle ----------

create table if not exists public.bk_venues (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.orgs(id) on delete cascade,
  name        text not null default '' check (char_length(name) <= 80),
  slug        text not null unique check (slug ~ '^[a-z0-9][a-z0-9-]{2,40}$'),
  settings    jsonb not null default '{}'::jsonb,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);
create index if not exists bk_venues_org_idx on public.bk_venues (org_id);

create table if not exists public.bk_areas (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  name        text not null default '' check (char_length(name) <= 40),
  sort        int not null default 0
);

create table if not exists public.bk_tables (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  area_id     uuid references public.bk_areas(id) on delete set null,
  name        text not null check (char_length(name) between 1 and 12),
  min_seats   int not null default 1 check (min_seats between 1 and 50),
  max_seats   int not null default 2 check (max_seats between 1 and 50),
  shape       text not null default 'square' check (shape in ('square','round','rect')),
  x           numeric not null default 40,
  y           numeric not null default 40,
  w           numeric not null default 60,
  h           numeric not null default 60,
  online      boolean not null default true,
  sort        int not null default 0,
  check (min_seats <= max_seats)
);
create index if not exists bk_tables_venue_idx on public.bk_tables (venue_id);

-- tavoli unibili (es. 12+13 per 6 persone)
create table if not exists public.bk_combos (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  table_ids   uuid[] not null check (cardinality(table_ids) between 2 and 6),
  min_seats   int not null default 1,
  max_seats   int not null check (max_seats between 1 and 80),
  online      boolean not null default true
);

-- turni (pranzo, cena…): giorni, primo e ultimo orario prenotabile, limite coperti ogni 15 minuti
create table if not exists public.bk_shifts (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  name        text not null default '' check (char_length(name) <= 30),
  days        int[] not null default '{1,2,3,4,5,6,7}',
  first_min   int not null check (first_min between 0 and 1800),
  last_min    int not null check (last_min between 0 and 1800),
  pacing      int check (pacing is null or pacing between 1 and 500),
  sort        int not null default 0,
  check (first_min <= last_min)
);

-- giorni o turni chiusi (ferie, eventi privati)
create table if not exists public.bk_closures (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  day         date not null,
  shift_id    uuid references public.bk_shifts(id) on delete cascade,
  note        text not null default '' check (char_length(note) <= 120)
);
create index if not exists bk_closures_idx on public.bk_closures (venue_id, day);
-- chiusura solo delle prenotazioni online (es. privatizzazione): lo staff può comunque prenotare
alter table public.bk_closures add column if not exists online_only boolean not null default false;

create table if not exists public.bk_guests (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  first_name  text not null default '' check (char_length(first_name) <= 60),
  last_name   text not null default '' check (char_length(last_name) <= 60),
  phone       text not null default '' check (char_length(phone) <= 30),
  email       text not null default '' check (char_length(email) <= 120),
  tags        text[] not null default '{}',
  notes       text not null default '' check (char_length(notes) <= 1000),
  lang        text not null default '' check (char_length(lang) <= 5),
  created_at  timestamptz not null default now()
);
alter table public.bk_guests add column if not exists birthday date;
create index if not exists bk_guests_venue_idx on public.bk_guests (venue_id);
create index if not exists bk_guests_phone_idx on public.bk_guests (venue_id, phone);

create table if not exists public.bk_reservations (
  id           uuid primary key default gen_random_uuid(),
  venue_id     uuid not null references public.bk_venues(id) on delete cascade,
  guest_id     uuid references public.bk_guests(id) on delete set null,
  day          date not null,
  start_min    int not null check (start_min between 0 and 1800),
  duration     int not null default 90 check (duration between 15 and 600),
  party        int not null check (party between 1 and 80),
  table_ids    uuid[] not null default '{}',
  status       text not null default 'prenotata' check (status in
                 ('attesa','prenotata','confermata','arrivata','parziale','seduta','conto','pagata','finita','no_show','annullata')),
  source       text not null default 'staff' check (source in ('online','telefono','walkin','staff')),
  guest_note   text not null default '' check (char_length(guest_note) <= 500),
  staff_note   text not null default '' check (char_length(staff_note) <= 500),
  tags         text[] not null default '{}',
  quoted_wait  int,
  manage_token uuid not null default gen_random_uuid() unique,
  seated_at    timestamptz,
  finished_at  timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
-- stato "arrivata": il cliente è arrivato ma non è ancora seduto
alter table public.bk_reservations add column if not exists arrived_at timestamptz;
alter table public.bk_reservations drop constraint if exists bk_reservations_status_check;
alter table public.bk_reservations add constraint bk_reservations_status_check check (status in
  ('attesa','prenotata','confermata','arrivata','parziale','seduta','conto','pagata','finita','no_show','annullata'));
-- tavolo scelto automaticamente da Book-in, da ricontrollare
alter table public.bk_reservations add column if not exists table_auto boolean not null default false;
create index if not exists bk_res_day_idx on public.bk_reservations (venue_id, day);
create index if not exists bk_res_guest_idx on public.bk_reservations (guest_id);

-- canale (google, instagram, sito…), lingua del cliente, email e notifiche già inviate
alter table public.bk_reservations add column if not exists channel text not null default '' check (char_length(channel) <= 20);
alter table public.bk_reservations add column if not exists lang text not null default '' check (char_length(lang) <= 5);
alter table public.bk_reservations add column if not exists confirmed_at timestamptz;
alter table public.bk_reservations add column if not exists confirm_sent_at timestamptz;
alter table public.bk_reservations add column if not exists reminder_sent_at timestamptz;
alter table public.bk_reservations add column if not exists review_sent_at timestamptz;
alter table public.bk_reservations add column if not exists push_sent_at timestamptz;
-- annullamento: chi ha annullato (cliente / staff), quando, ed email di avviso già inviata
alter table public.bk_reservations add column if not exists cancelled_by text check (cancelled_by in ('cliente','staff'));
alter table public.bk_reservations add column if not exists cancelled_at timestamptz;
alter table public.bk_reservations add column if not exists cancel_sent_at timestamptz;
-- consenso a ricevere novità dal locale (facoltativo, dalla pagina pubblica)
alter table public.bk_guests add column if not exists marketing_ok boolean not null default false;
alter table public.bk_guests add column if not exists marketing_at timestamptz;
-- link segreto per collegare i dispositivi dello staff
alter table public.bk_venues add column if not exists staff_key uuid not null default gen_random_uuid();

-- nota del giorno (briefing)
create table if not exists public.bk_day_notes (
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  day         date not null,
  note        text not null default '' check (char_length(note) <= 500),
  updated_at  timestamptz not null default now(),
  primary key (venue_id, day)
);

-- tavoli bloccati per un giorno o per un turno (rotti, tenuti per il titolare…)
create table if not exists public.bk_blocks (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  table_id    uuid not null references public.bk_tables(id) on delete cascade,
  day         date not null,
  shift_id    uuid references public.bk_shifts(id) on delete cascade,
  note        text not null default '' check (char_length(note) <= 200),
  created_at  timestamptz not null default now()
);
create index if not exists bk_blocks_idx on public.bk_blocks (venue_id, day);

-- logo e foto della pagina pubblica (immagini già ridotte dall'app)
create table if not exists public.bk_media (
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  kind        text not null check (kind in ('logo','cover')),
  data        text not null check (data ~ '^data:image/(png|jpeg|webp);base64,' and char_length(data) <= 450000),
  updated_at  timestamptz not null default now(),
  primary key (venue_id, kind)
);

-- dispositivi dello staff collegati con il link (iPad della sala, telefoni)
create table if not exists public.bk_staff_devices (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  name        text not null default '' check (char_length(name) <= 60),
  created_at  timestamptz not null default now(),
  last_seen   timestamptz not null default now(),
  unique (venue_id, user_id)
);

-- dispositivi che ricevono le notifiche delle nuove prenotazioni online
create table if not exists public.bk_push_subs (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.bk_venues(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  endpoint    text not null check (endpoint ~ '^https://' and char_length(endpoint) <= 1000),
  p256dh      text not null check (char_length(p256dh) between 80 and 100),
  auth        text not null check (char_length(auth) between 16 and 30),
  created_at  timestamptz not null default now(),
  unique (venue_id, endpoint)
);

-- ---------- Sicurezza: ogni locale vede solo i propri dati ----------

create or replace function public.bk_is_venue_admin(p_venue uuid)
returns boolean language sql stable security definer
set search_path = public
as $$
  select exists (select 1 from public.bk_venues v
                 where v.id = p_venue and public.is_org_admin(v.org_id));
$$;

-- admin oppure dispositivo dello staff collegato a questo locale
create or replace function public.bk_is_venue_staff(p_venue uuid)
returns boolean language sql stable security definer
set search_path = public
as $$
  select public.bk_is_venue_admin(p_venue)
      or exists (select 1 from public.bk_staff_devices d where d.venue_id = p_venue and d.user_id = auth.uid());
$$;

alter table public.bk_venues enable row level security;
alter table public.bk_areas enable row level security;
alter table public.bk_tables enable row level security;
alter table public.bk_combos enable row level security;
alter table public.bk_shifts enable row level security;
alter table public.bk_closures enable row level security;
alter table public.bk_guests enable row level security;
alter table public.bk_reservations enable row level security;
alter table public.bk_day_notes enable row level security;
alter table public.bk_blocks enable row level security;
alter table public.bk_media enable row level security;
alter table public.bk_staff_devices enable row level security;
alter table public.bk_push_subs enable row level security;

drop policy if exists bk_venues_admin on public.bk_venues;
create policy bk_venues_admin on public.bk_venues for all to authenticated
  using (public.is_org_admin(org_id)) with check (public.is_org_admin(org_id));

do $$
declare t text;
begin
  foreach t in array array['bk_areas','bk_tables','bk_combos','bk_shifts','bk_closures','bk_guests','bk_reservations','bk_day_notes','bk_blocks','bk_media','bk_staff_devices'] loop
    execute format('drop policy if exists %I on public.%I', t || '_admin', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.bk_is_venue_admin(venue_id)) with check (public.bk_is_venue_admin(venue_id))', t || '_admin', t);
  end loop;
  -- lo staff vede sala, tavoli, turni e chiusure, ma non li modifica
  foreach t in array array['bk_areas','bk_tables','bk_combos','bk_shifts','bk_closures'] loop
    execute format('drop policy if exists %I on public.%I', t || '_staff', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.bk_is_venue_staff(venue_id))', t || '_staff', t);
  end loop;
  -- lo staff gestisce clienti e prenotazioni (senza eliminarli), note del giorno e tavoli bloccati
  foreach t in array array['bk_guests','bk_reservations'] loop
    execute format('drop policy if exists %I on public.%I', t || '_staff', t);
    execute format('drop policy if exists %I on public.%I', t || '_staff_ins', t);
    execute format('drop policy if exists %I on public.%I', t || '_staff_upd', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.bk_is_venue_staff(venue_id))', t || '_staff', t);
    execute format('create policy %I on public.%I for insert to authenticated with check (public.bk_is_venue_staff(venue_id))', t || '_staff_ins', t);
    execute format('create policy %I on public.%I for update to authenticated using (public.bk_is_venue_staff(venue_id)) with check (public.bk_is_venue_staff(venue_id))', t || '_staff_upd', t);
  end loop;
  foreach t in array array['bk_day_notes','bk_blocks'] loop
    execute format('drop policy if exists %I on public.%I', t || '_staff', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.bk_is_venue_staff(venue_id)) with check (public.bk_is_venue_staff(venue_id))', t || '_staff', t);
  end loop;
end $$;

drop policy if exists bk_venues_staff on public.bk_venues;
create policy bk_venues_staff on public.bk_venues for select to authenticated
  using (public.bk_is_venue_staff(id));
-- un dispositivo vede il proprio collegamento
drop policy if exists bk_staff_devices_self on public.bk_staff_devices;
create policy bk_staff_devices_self on public.bk_staff_devices for select to authenticated
  using (user_id = auth.uid());
-- le iscrizioni alle notifiche passano solo dalle funzioni bk_push_*
revoke all on public.bk_push_subs from anon, authenticated;

-- aggiornamento in tempo reale delle prenotazioni su tutti i dispositivi
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
                     and schemaname = 'public' and tablename = 'bk_reservations') then
    execute 'alter publication supabase_realtime add table public.bk_reservations';
  end if;
end $$;

-- permessi sulle tabelle: chi entra nell'app può leggere e scrivere, ma solo le righe che le regole qui sopra gli permettono
revoke all on public.bk_venues, public.bk_areas, public.bk_tables, public.bk_combos, public.bk_shifts,
  public.bk_closures, public.bk_guests, public.bk_reservations, public.bk_day_notes, public.bk_blocks,
  public.bk_media, public.bk_staff_devices from anon;
grant select, insert, update, delete on public.bk_venues, public.bk_areas, public.bk_tables, public.bk_combos,
  public.bk_shifts, public.bk_closures, public.bk_guests, public.bk_reservations, public.bk_day_notes,
  public.bk_blocks, public.bk_media to authenticated;
-- dispositivi dello staff: il titolare li vede e li scollega (il collegamento passa da bk_join_venue)
grant select, delete on public.bk_staff_devices to authenticated;

-- updated_at automatico
create or replace function public.bk_touch() returns trigger language plpgsql
set search_path = public
as $$ begin new.updated_at := now(); return new; end; $$;
drop trigger if exists bk_res_touch on public.bk_reservations;
create trigger bk_res_touch before update on public.bk_reservations for each row execute function public.bk_touch();

-- chi annulla: il cliente passa da bk_public_cancel (cancelled_by = 'cliente'), ogni altro annullamento è dello staff
create or replace function public.bk_cancel_mark() returns trigger language plpgsql
set search_path = public
as $$ begin
  if new.status = 'annullata' and old.status is distinct from 'annullata' then
    new.cancelled_at := now();
    if new.cancelled_by is null then new.cancelled_by := 'staff'; end if;
  elsif new.status <> 'annullata' and old.status = 'annullata' then
    new.cancelled_at := null; new.cancelled_by := null;
  end if;
  return new;
end; $$;
drop trigger if exists bk_res_cancel on public.bk_reservations;
create trigger bk_res_cancel before update on public.bk_reservations for each row execute function public.bk_cancel_mark();

-- la corona (tag 'Fondatore') non si può togliere: se una modifica la toglie, viene rimessa
create or replace function public.bk_keep_crown() returns trigger language plpgsql
set search_path = public
as $$ begin
  if 'Fondatore' = any(coalesce(old.tags, '{}')) and not ('Fondatore' = any(coalesce(new.tags, '{}'))) then
    new.tags := array_prepend('Fondatore', coalesce(new.tags, '{}'));
  end if;
  return new;
end; $$;
drop trigger if exists bk_guest_crown on public.bk_guests;
create trigger bk_guest_crown before update of tags on public.bk_guests for each row execute function public.bk_keep_crown();
drop trigger if exists bk_res_crown on public.bk_reservations;
create trigger bk_res_crown before update of tags on public.bk_reservations for each row execute function public.bk_keep_crown();

-- ---------- Impostazioni del locale (con valori di partenza) ----------

-- durata del tavolo in minuti per numero di persone; impostabile in settings.durations, es. {"2":75,"4":90,"6":120}
create or replace function public.bk_duration(p_settings jsonb, p_party int)
returns int language sql immutable
set search_path = public
as $$
  select coalesce(
    (select (value)::int from jsonb_each_text(coalesce(p_settings->'durations', '{}'::jsonb))
      where key ~ '^[0-9]+$' and key::int >= p_party order by key::int limit 1),
    (select (value)::int from jsonb_each_text(coalesce(p_settings->'durations', '{}'::jsonb))
      where key ~ '^[0-9]+$' order by key::int desc limit 1),
    case when (p_settings->>'duration') ~ '^[0-9]+$' then (p_settings->>'duration')::int end,
    90);
$$;

create or replace function public.bk_setting_int(p_settings jsonb, p_key text, p_default int)
returns int language sql immutable
set search_path = public
as $$
  select case when (p_settings->>p_key) ~ '^[0-9]+$' then (p_settings->>p_key)::int else p_default end;
$$;

-- ---------- Motore di disponibilità ----------

-- Un insieme di tavoli è libero in [start, start+duration)?
create or replace function public.bk_tables_free(p_venue uuid, p_day date, p_start int, p_duration int, p_tables uuid[], p_skip uuid)
returns boolean language sql stable
set search_path = public
as $$
  select not exists (
    select 1 from public.bk_reservations r
    where r.venue_id = p_venue and r.day = p_day and r.id is distinct from p_skip
      and r.status not in ('annullata','no_show','finita','attesa')
      and r.table_ids && p_tables
      and r.start_min < p_start + p_duration and p_start < r.start_min + r.duration)
  and not exists (
    select 1 from public.bk_blocks b
    left join public.bk_shifts s on s.id = b.shift_id
    where b.venue_id = p_venue and b.day = p_day and b.table_id = any(p_tables)
      and (b.shift_id is null or p_start between s.first_min and s.last_min));
$$;

-- Miglior tavolo (o combinazione) libero: il più piccolo che basta; null se nessuno.
create or replace function public.bk_pick_tables(p_venue uuid, p_day date, p_start int, p_duration int, p_party int, p_online_only boolean, p_skip uuid)
returns uuid[] language plpgsql stable
set search_path = public
as $$
declare
  r record;
begin
  for r in
    select array[t.id] as ids, t.max_seats as cap, 0 as kind, t.sort
    from public.bk_tables t
    where t.venue_id = p_venue and p_party between t.min_seats and t.max_seats and (t.online or not p_online_only)
    union all
    select c.table_ids, c.max_seats, 1, 0
    from public.bk_combos c
    where c.venue_id = p_venue and p_party between c.min_seats and c.max_seats and (c.online or not p_online_only)
    order by cap, kind, sort
  loop
    if public.bk_tables_free(p_venue, p_day, p_start, p_duration, r.ids, p_skip) then
      return r.ids;
    end if;
  end loop;
  return null;
end;
$$;

-- Il giorno/turno è aperto? Restituisce il turno che contiene l'orario.
create or replace function public.bk_shift_at(p_venue uuid, p_day date, p_start int)
returns uuid language sql stable
set search_path = public
as $$
  select s.id from public.bk_shifts s
  where s.venue_id = p_venue and extract(isodow from p_day)::int = any(s.days)
    and p_start between s.first_min and s.last_min
    and not exists (select 1 from public.bk_closures c where c.venue_id = p_venue and c.day = p_day
                    and (c.shift_id is null or c.shift_id = s.id))
  order by s.sort, s.first_min limit 1;
$$;

-- Coperti che iniziano nella fascia di 15 minuti (pacing)
create or replace function public.bk_covers_in_slot(p_venue uuid, p_day date, p_start int, p_skip uuid)
returns int language sql stable
set search_path = public
as $$
  select coalesce(sum(r.party), 0)::int from public.bk_reservations r
  where r.venue_id = p_venue and r.day = p_day and r.id is distinct from p_skip
    and r.status not in ('annullata','no_show','attesa')
    and r.start_min >= (p_start / 15) * 15 and r.start_min < (p_start / 15) * 15 + 15;
$$;

-- Ora locale del ristorante (Bruxelles)
create or replace function public.bk_now_local() returns timestamp language sql stable
as $$ select now() at time zone 'Europe/Brussels'; $$;

-- Orari prenotabili online per un giorno e un numero di persone
create or replace function public.bk_available_times(p_venue uuid, p_day date, p_party int)
returns table (start_min int, shift_id uuid)
language plpgsql stable
set search_path = public
as $$
declare
  v_set jsonb;
  v_dur int;
  v_now timestamp := public.bk_now_local();
  v_min_adv int;
  v_max_days int;
  s record;
  t int;
begin
  select settings into v_set from public.bk_venues where id = p_venue and active;
  if v_set is null then return; end if;
  -- prenotazioni online chiuse dal locale (interruttore nell'app)
  if coalesce(v_set->>'onlineOpen', 'true') = 'false' then return; end if;
  v_min_adv := public.bk_setting_int(v_set, 'minAdvanceMin', 60);
  v_max_days := public.bk_setting_int(v_set, 'maxDaysAhead', 60);
  if p_party < 1 or p_party > public.bk_setting_int(v_set, 'maxPartyOnline', 8) then return; end if;
  if p_day < v_now::date or p_day > v_now::date + v_max_days then return; end if;
  v_dur := public.bk_duration(v_set, p_party);
  for s in
    select * from public.bk_shifts sh
    where sh.venue_id = p_venue and extract(isodow from p_day)::int = any(sh.days)
      and not exists (select 1 from public.bk_closures c where c.venue_id = p_venue and c.day = p_day
                      and (c.shift_id is null or c.shift_id = sh.id))
    order by sh.first_min
  loop
    t := s.first_min;
    while t <= s.last_min loop
      if (p_day + make_interval(mins => t)) >= v_now + make_interval(mins => v_min_adv)
         and (s.pacing is null or public.bk_covers_in_slot(p_venue, p_day, t, null) + p_party <= s.pacing)
         and public.bk_pick_tables(p_venue, p_day, t, v_dur, p_party, true, null) is not null then
        start_min := t; shift_id := s.id;
        return next;
      end if;
      t := t + 15;
    end loop;
  end loop;
end;
$$;

-- ---------- Pagina pubblica (senza login, tramite lo slug del locale) ----------

create or replace function public.bk_public_venue(p_slug text)
returns json language sql stable security definer
set search_path = public
as $$
  select json_build_object(
    'name', v.name,
    'maxParty', public.bk_setting_int(v.settings, 'maxPartyOnline', 8),
    'maxDaysAhead', public.bk_setting_int(v.settings, 'maxDaysAhead', 60),
    'phone', coalesce(v.settings->>'phone', ''),
    'address', coalesce(v.settings->>'address', ''),
    'message', coalesce(v.settings->>'publicMessage', ''),
    'lang', coalesce(v.settings->>'defaultLang', 'fr'),
    'accent', coalesce(v.settings->>'accent', ''),
    'open', coalesce(v.settings->>'onlineOpen', 'true') <> 'false',
    'email', coalesce(v.settings->>'replyTo', ''),
    'emails', coalesce(v.settings->>'emailsOn', 'false') = 'true',
    'xmas', coalesce(v.settings->>'xmas', 'true') <> 'false',
    'logo', (select m.data from public.bk_media m where m.venue_id = v.id and m.kind = 'logo'),
    'cover', (select m.data from public.bk_media m where m.venue_id = v.id and m.kind = 'cover'),
    'days', (select coalesce(json_agg(distinct d), '[]'::json) from public.bk_shifts s, unnest(s.days) d where s.venue_id = v.id))
  from public.bk_venues v where v.slug = lower(p_slug) and v.active;
$$;

create or replace function public.bk_public_times(p_slug text, p_day date, p_party int)
returns json language plpgsql stable security definer
set search_path = public
as $$
declare v_id uuid;
begin
  select id into v_id from public.bk_venues where slug = lower(p_slug) and active;
  if v_id is null then return null; end if;
  return coalesce((select json_agg(a.start_min order by a.start_min) from public.bk_available_times(v_id, p_day, p_party) a), '[]'::json);
end;
$$;

create or replace function public.bk_norm_phone(p text)
returns text language sql immutable
set search_path = public
as $$
  select case
    when x ~ '^00' then '+' || substr(x, 3)
    when x ~ '^0[0-9]' then '+32' || substr(x, 2)
    else x end
  from (select regexp_replace(coalesce(p, ''), '[^0-9+]', '', 'g') as x) q;
$$;

-- (versione con canale, occasione e consenso: sostituisce quella a 10 parametri)
drop function if exists public.bk_public_book(text, date, int, int, text, text, text, text, text, text);
create or replace function public.bk_public_book(
  p_slug text, p_day date, p_start int, p_party int,
  p_first text, p_last text, p_phone text, p_email text, p_note text, p_lang text,
  p_channel text default '', p_tags text[] default '{}', p_marketing boolean default false)
returns json language plpgsql volatile security definer
set search_path = public
as $$
declare
  v public.bk_venues%rowtype;
  v_phone text := public.bk_norm_phone(p_phone);
  v_email text := lower(trim(coalesce(p_email, '')));
  v_channel text := left(regexp_replace(lower(coalesce(p_channel, '')), '[^a-z0-9-]', '', 'g'), 20);
  v_tags text[];
  v_vip boolean;
  v_dur int;
  v_tables uuid[];
  v_guest uuid;
  r public.bk_reservations%rowtype;
begin
  select * into v from public.bk_venues where slug = lower(p_slug) and active;
  if not found then raise exception 'locale non trovato'; end if;
  -- obbligatori: nome, telefono (per avvisare il cliente in caso di imprevisti) ed email (conferma, promemoria e recensione)
  if char_length(trim(coalesce(p_first, ''))) < 1 or v_email = '' or char_length(v_phone) < 8 then
    raise exception 'dati mancanti';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'email non valida'; end if;
  -- solo le occasioni previste dalla pagina pubblica diventano tag
  select coalesce(array_agg(distinct t), '{}') into v_tags from unnest(coalesce(p_tags, '{}')) t
   where t in ('Compleanno','Anniversario','Appuntamento','Cena di lavoro','Festa','Laurea','Proposta di matrimonio');
  -- easter egg: il fondatore di Book-in riceve la corona (nel codice solo impronte, nessun dato in chiaro)
  v_vip := encode(sha256(convert_to(v_phone, 'UTF8')), 'hex') = 'f10625055db630ab7dde2b8b22ac02be51588968b3bef6e8968942c5da5f0dcc'
        or encode(sha256(convert_to(v_email, 'UTF8')), 'hex') = 'e5c0800572af0dbb751c308d086239f277b57ae81286ebd4c05301fbae117a14';
  if v_vip then v_tags := array_append(array_remove(v_tags, 'Fondatore'), 'Fondatore'); end if;
  -- serializza le prenotazioni dello stesso locale per evitare doppie assegnazioni
  perform pg_advisory_xact_lock(hashtext(v.id::text));
  if not exists (select 1 from public.bk_available_times(v.id, p_day, p_party) a where a.start_min = p_start) then
    raise exception 'orario non disponibile';
  end if;
  -- massimo 3 prenotazioni future attive per cliente (stessa email o stesso telefono)
  if (select count(*) from public.bk_reservations x join public.bk_guests g on g.id = x.guest_id
      where x.venue_id = v.id and (lower(g.email) = v_email or (v_phone <> '' and g.phone = v_phone)) and x.day >= public.bk_now_local()::date
        and x.status in ('prenotata','confermata')) >= 3 then
    raise exception 'troppe prenotazioni';
  end if;
  v_dur := public.bk_duration(v.settings, p_party);
  v_tables := public.bk_pick_tables(v.id, p_day, p_start, v_dur, p_party, true, null);
  -- cliente già noto: prima per telefono (se c'è), poi per email
  if v_phone <> '' then
    select id into v_guest from public.bk_guests where venue_id = v.id and phone = v_phone order by created_at limit 1;
  end if;
  if v_guest is null then
    select id into v_guest from public.bk_guests where venue_id = v.id and lower(email) = v_email order by created_at limit 1;
  end if;
  if v_guest is null then
    insert into public.bk_guests(venue_id, first_name, last_name, phone, email, lang, marketing_ok, marketing_at)
    values (v.id, left(trim(p_first), 60), left(trim(coalesce(p_last, '')), 60), v_phone, left(v_email, 120), left(coalesce(p_lang, ''), 5),
            coalesce(p_marketing, false), case when coalesce(p_marketing, false) then now() end)
    returning id into v_guest;
  else
    update public.bk_guests set email = case when v_email <> '' then left(v_email, 120) else email end,
      phone = case when phone = '' and v_phone <> '' then v_phone else phone end,
      lang = case when coalesce(p_lang, '') <> '' then left(p_lang, 5) else lang end,
      marketing_ok = marketing_ok or coalesce(p_marketing, false),
      marketing_at = case when coalesce(p_marketing, false) and not marketing_ok then now() else marketing_at end
    where id = v_guest;
  end if;
  if v_vip then
    update public.bk_guests set tags = array_append(array_remove(tags, 'Fondatore'), 'Fondatore') where id = v_guest;
  end if;
  insert into public.bk_reservations(venue_id, guest_id, day, start_min, duration, party, table_ids, table_auto, status, source, channel, lang, tags, guest_note)
  values (v.id, v_guest, p_day, p_start, v_dur, p_party, coalesce(v_tables, '{}'), v_tables is not null, 'prenotata', 'online',
          v_channel, left(coalesce(p_lang, ''), 5), v_tags, left(coalesce(p_note, ''), 500))
  returning * into r;
  return json_build_object('token', r.manage_token, 'day', r.day, 'start', r.start_min, 'party', r.party, 'name', v.name,
    'emails', coalesce(v.settings->>'emailsOn', 'false') = 'true', 'vip', v_vip);
end;
$$;

-- corona anche quando lo staff crea o corregge la scheda cliente del fondatore (stesse impronte della prenotazione online;
-- il telefono viene normalizzato, quindi vale anche scritto «0470 …» o «+32 470 …»)
create or replace function public.bk_is_founder(p_phone text, p_email text)
returns boolean language sql immutable
set search_path = public
as $$
  select encode(sha256(convert_to(public.bk_norm_phone(p_phone), 'UTF8')), 'hex') = 'f10625055db630ab7dde2b8b22ac02be51588968b3bef6e8968942c5da5f0dcc'
      or encode(sha256(convert_to(lower(trim(coalesce(p_email, ''))), 'UTF8')), 'hex') = 'e5c0800572af0dbb751c308d086239f277b57ae81286ebd4c05301fbae117a14';
$$;
revoke all on function public.bk_is_founder(text, text) from public, anon, authenticated;

create or replace function public.bk_founder_crown() returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  if not ('Fondatore' = any(coalesce(new.tags, '{}'))) and public.bk_is_founder(new.phone, new.email) then
    new.tags := array_prepend('Fondatore', coalesce(new.tags, '{}'));
  end if;
  return new;
end;
$$;
revoke all on function public.bk_founder_crown() from public, anon, authenticated;
drop trigger if exists bk_guest_founder on public.bk_guests;
create trigger bk_guest_founder before insert or update of phone, email on public.bk_guests
  for each row execute function public.bk_founder_crown();

-- corona sulle schede cliente già esistenti del fondatore
update public.bk_guests set tags = array_prepend('Fondatore', tags)
 where not ('Fondatore' = any(tags)) and public.bk_is_founder(phone, email);

-- Primi giorni con posti liberi (quando il giorno scelto è pieno)
create or replace function public.bk_public_next(p_slug text, p_party int, p_from date)
returns json language plpgsql stable security definer
set search_path = public
as $$
declare v public.bk_venues%rowtype; d date; v_first int; v_out json[] := '{}'; v_max int;
begin
  select * into v from public.bk_venues where slug = lower(p_slug) and active;
  if not found then return '[]'::json; end if;
  v_max := public.bk_setting_int(v.settings, 'maxDaysAhead', 60);
  d := greatest(p_from + 1, public.bk_now_local()::date);
  while d <= least(p_from + 31, public.bk_now_local()::date + v_max) and coalesce(array_length(v_out, 1), 0) < 3 loop
    select min(a.start_min) into v_first from public.bk_available_times(v.id, d, p_party) a;
    if v_first is not null then v_out := v_out || json_build_object('day', d, 'first', v_first); end if;
    d := d + 1;
  end loop;
  return coalesce(array_to_json(v_out), '[]'::json);
end;
$$;

-- Il cliente vede / annulla la propria prenotazione dal link ricevuto
create or replace function public.bk_public_manage(p_token uuid)
returns json language sql stable security definer
set search_path = public
as $$
  select json_build_object('day', r.day, 'start', r.start_min, 'party', r.party, 'status', r.status,
    'name', v.name, 'slug', v.slug, 'phone', coalesce(v.settings->>'phone', ''),
    'first_name', coalesce(g.first_name, ''),
    'address', coalesce(v.settings->>'address', ''),
    'accent', coalesce(v.settings->>'accent', ''),
    'can_cancel', r.status in ('prenotata','confermata')
       and (r.day + make_interval(mins => r.start_min)) > public.bk_now_local(),
    'can_confirm', r.status = 'prenotata'
       and (r.day + make_interval(mins => r.start_min)) > public.bk_now_local())
  from public.bk_reservations r join public.bk_venues v on v.id = r.venue_id
  left join public.bk_guests g on g.id = r.guest_id
  where r.manage_token = p_token;
$$;

create or replace function public.bk_public_cancel(p_token uuid)
returns boolean language plpgsql volatile security definer
set search_path = public
as $$
begin
  update public.bk_reservations set status = 'annullata', cancelled_by = 'cliente'
   where manage_token = p_token and status in ('prenotata','confermata')
     and (day + make_interval(mins => start_min)) > public.bk_now_local();
  return found;
end;
$$;

-- Il cliente conferma la presenza dal link del promemoria
create or replace function public.bk_public_confirm(p_token uuid)
returns boolean language plpgsql volatile security definer
set search_path = public
as $$
begin
  update public.bk_reservations set status = 'confermata', confirmed_at = now()
   where manage_token = p_token and status = 'prenotata'
     and (day + make_interval(mins => start_min)) > public.bk_now_local();
  return found or exists (select 1 from public.bk_reservations where manage_token = p_token and status = 'confermata');
end;
$$;

-- ---------- Admin ----------

-- Un dispositivo dello staff si collega al locale con il link segreto
create or replace function public.bk_join_venue(p_key uuid, p_name text)
returns json language plpgsql volatile security definer
set search_path = public
as $$
declare v public.bk_venues%rowtype;
begin
  if auth.uid() is null then raise exception 'non autorizzato'; end if;
  select * into v from public.bk_venues where staff_key = p_key and active;
  if not found then raise exception 'link non valido'; end if;
  insert into public.bk_staff_devices(venue_id, user_id, name)
  values (v.id, auth.uid(), left(coalesce(nullif(trim(p_name), ''), 'Dispositivo'), 60))
  on conflict (venue_id, user_id) do update set last_seen = now(), name = excluded.name;
  return json_build_object('venue_id', v.id, 'name', v.name);
end;
$$;

-- Notifiche: iscrizione / cancellazione di questo dispositivo, numero di dispositivi iscritti
create or replace function public.bk_push_register(p_venue uuid, p_endpoint text, p_p256dh text, p_auth text)
returns boolean language plpgsql volatile security definer
set search_path = public
as $$
begin
  if not public.bk_is_venue_staff(p_venue) then raise exception 'non autorizzato'; end if;
  delete from public.bk_push_subs where venue_id = p_venue and endpoint = p_endpoint;
  insert into public.bk_push_subs(venue_id, user_id, endpoint, p256dh, auth) values (p_venue, auth.uid(), p_endpoint, p_p256dh, p_auth);
  return true;
end;
$$;
create or replace function public.bk_push_unregister(p_venue uuid, p_endpoint text)
returns boolean language plpgsql volatile security definer
set search_path = public
as $$
begin
  if not public.bk_is_venue_staff(p_venue) then raise exception 'non autorizzato'; end if;
  delete from public.bk_push_subs where venue_id = p_venue and endpoint = p_endpoint;
  return found;
end;
$$;
create or replace function public.bk_push_count(p_venue uuid)
returns int language sql stable security definer
set search_path = public
as $$
  select case when public.bk_is_venue_staff(p_venue)
    then (select count(*)::int from public.bk_push_subs where venue_id = p_venue) else 0 end;
$$;

-- Crea il primo locale dell'account (riusa l'organizzazione di Rush, se c'è)
create or replace function public.bk_create_venue(p_name text, p_slug text)
returns uuid language plpgsql volatile security definer
set search_path = public
as $$
declare v_org uuid; v_id uuid;
begin
  if auth.uid() is null then raise exception 'non autorizzato'; end if;
  v_org := public.ensure_org();
  insert into public.bk_venues(org_id, name, slug, settings)
  values (v_org, left(trim(p_name), 80), lower(trim(p_slug)),
          '{"durations":{"2":90,"4":90,"6":120,"20":150},"maxPartyOnline":8,"minAdvanceMin":60,"maxDaysAhead":60,"defaultLang":"fr"}')
  returning id into v_id;
  insert into public.bk_areas(venue_id, name, sort) values (v_id, 'Sala', 0);
  insert into public.bk_shifts(venue_id, name, days, first_min, last_min, pacing, sort) values
    (v_id, 'Pranzo', '{1,2,3,4,5,6,7}', 720, 840, null, 0),
    (v_id, 'Cena', '{1,2,3,4,5,6,7}', 1110, 1320, null, 1);
  return v_id;
end;
$$;

-- Tavolo migliore per lo staff (anche tavoli non prenotabili online)
create or replace function public.bk_suggest_tables(p_venue uuid, p_day date, p_start int, p_duration int, p_party int, p_skip uuid)
returns uuid[] language plpgsql stable security definer
set search_path = public
as $$
begin
  if not public.bk_is_venue_staff(p_venue) then raise exception 'non autorizzato'; end if;
  return public.bk_pick_tables(p_venue, p_day, p_start, p_duration, p_party, false, p_skip);
end;
$$;

-- Statistiche cliente (visite, no-show, ultima visita)
create or replace function public.bk_guest_stats(p_venue uuid)
returns table (guest_id uuid, visits int, no_shows int, cancels int, last_visit date, next_visit date)
language sql stable security definer
set search_path = public
as $$
  select r.guest_id,
    count(*) filter (where r.status in ('seduta','conto','pagata','finita'))::int,
    count(*) filter (where r.status = 'no_show')::int,
    count(*) filter (where r.status = 'annullata')::int,
    max(r.day) filter (where r.status in ('seduta','conto','pagata','finita')),
    min(r.day) filter (where r.day >= public.bk_now_local()::date and r.status in ('prenotata','confermata'))
  from public.bk_reservations r
  where r.venue_id = p_venue and r.guest_id is not null and public.bk_is_venue_staff(p_venue)
  group by r.guest_id;
$$;

-- ---------- Lavori automatici della funzione "bookin" (chiave di servizio) ----------

-- Notifiche per le nuove prenotazioni online (una volta sola per prenotazione)
create or replace function public.bk_job_push()
returns json language plpgsql volatile security definer
set search_path = public
as $$
declare v_out json;
begin
  with fresh as (
    update public.bk_reservations r set push_sent_at = now()
     where r.source = 'online' and r.push_sent_at is null
    returning r.*
  ), msgs as (
    select s.endpoint, s.p256dh, s.auth,
      'Nuova prenotazione online' as title,
      trim(coalesce(g.first_name, '') || ' ' || coalesce(g.last_name, '')) || ' · ' || f.party || ' pers. · '
        || to_char(f.day, 'DD/MM') || ' ' || lpad((f.start_min / 60)::text, 2, '0') || ':' || lpad((f.start_min % 60)::text, 2, '0')
        || case when f.channel <> '' then ' · ' || initcap(f.channel) else '' end as body,
      'bookin/#oggi' as url,
      'bk-' || f.id as tag
    from fresh f
    join public.bk_push_subs s on s.venue_id = f.venue_id
    left join public.bk_guests g on g.id = f.guest_id
    where f.created_at > now() - interval '30 minutes'
  )
  select coalesce(json_agg(msgs), '[]'::json) into v_out from msgs;
  return v_out;
end;
$$;

create or replace function public.bk_job_push_gone(p_endpoints text[])
returns int language sql volatile security definer
set search_path = public
as $$
  with d as (delete from public.bk_push_subs where endpoint = any(p_endpoints) returning 1) select count(*)::int from d;
$$;

-- Email da inviare: le prende e le segna come inviate (se l'invio fallisce, bk_job_email_unclaim le rimette in coda)
create or replace function public.bk_job_email_claim(p_kind text, p_limit int default 40)
returns json language plpgsql volatile security definer
set search_path = public
as $$
declare v_now timestamp := public.bk_now_local(); v_ids uuid[]; v_out json;
begin
  if p_kind = 'confirm' then
    select array_agg(id) into v_ids from (
      select r.id from public.bk_reservations r
      join public.bk_venues v on v.id = r.venue_id and v.active
      join public.bk_guests g on g.id = r.guest_id
      where r.confirm_sent_at is null and r.status in ('prenotata','confermata') and g.email <> ''
        and coalesce(v.settings->>'emailsOn', 'false') = 'true'
        and r.created_at >= coalesce(nullif(v.settings->>'emailsOnSince', '')::timestamptz, now())
        and (r.day + make_interval(mins => r.start_min)) > v_now
      order by r.created_at limit p_limit for update of r skip locked) q;
    update public.bk_reservations set confirm_sent_at = now() where id = any(v_ids);
  elsif p_kind = 'reminder' then
    if extract(hour from v_now) < 10 then return '[]'::json; end if;
    select array_agg(id) into v_ids from (
      select r.id from public.bk_reservations r
      join public.bk_venues v on v.id = r.venue_id and v.active
      join public.bk_guests g on g.id = r.guest_id
      where r.reminder_sent_at is null and r.status = 'prenotata' and g.email <> ''
        and coalesce(v.settings->>'emailsOn', 'false') = 'true'
        and coalesce(v.settings->>'remindersOn', 'true') <> 'false'
        and r.day = v_now::date + 1 and r.created_at < now() - interval '12 hours'
        -- mai il promemoria «a domani» se quel giorno (o quel turno) il locale è chiuso
        and not exists (select 1 from public.bk_closures c left join public.bk_shifts s on s.id = c.shift_id
                        where c.venue_id = r.venue_id and c.day = r.day and not c.online_only
                          and (c.shift_id is null or r.start_min between s.first_min and s.last_min))
      order by r.start_min limit p_limit for update of r skip locked) q;
    update public.bk_reservations set reminder_sent_at = now() where id = any(v_ids);
  elsif p_kind = 'review' then
    if extract(hour from v_now) < 11 then return '[]'::json; end if;
    select array_agg(id) into v_ids from (
      select r.id from public.bk_reservations r
      join public.bk_venues v on v.id = r.venue_id and v.active
      join public.bk_guests g on g.id = r.guest_id
      where r.review_sent_at is null and r.status = 'finita' and g.email <> ''
        and coalesce(v.settings->>'emailsOn', 'false') = 'true'
        and coalesce(v.settings->>'reviewOn', 'false') = 'true' and coalesce(v.settings->>'reviewUrl', '') ~ '^https://'
        and r.day = v_now::date - 1
        and r.day >= coalesce(nullif(v.settings->>'emailsOnSince', '')::timestamptz, now())::date
      order by r.start_min limit p_limit for update of r skip locked) q;
    update public.bk_reservations set review_sent_at = now() where id = any(v_ids);
  elsif p_kind = 'cancel' then
    -- avviso al cliente quando annulla il ristorante (2 minuti di attesa: se lo staff ci ripensa, non parte)
    select array_agg(id) into v_ids from (
      select r.id from public.bk_reservations r
      join public.bk_venues v on v.id = r.venue_id and v.active
      join public.bk_guests g on g.id = r.guest_id
      where r.cancel_sent_at is null and r.status = 'annullata' and r.cancelled_by = 'staff' and g.email <> ''
        and coalesce(v.settings->>'emailsOn', 'false') = 'true'
        and r.cancelled_at < now() - interval '2 minutes'
        and r.cancelled_at >= coalesce(nullif(v.settings->>'emailsOnSince', '')::timestamptz, now())
        and (r.day + make_interval(mins => r.start_min)) > v_now
      order by r.cancelled_at limit p_limit for update of r skip locked) q;
    update public.bk_reservations set cancel_sent_at = now() where id = any(v_ids);
  else
    raise exception 'tipo sconosciuto';
  end if;
  if v_ids is null then return '[]'::json; end if;
  select coalesce(json_agg(json_build_object(
    'id', r.id, 'kind', p_kind, 'email', g.email, 'first_name', g.first_name, 'last_name', g.last_name,
    'lang', coalesce(nullif(r.lang, ''), nullif(g.lang, ''), v.settings->>'defaultLang', 'fr'),
    'day', r.day, 'start', r.start_min, 'party', r.party, 'token', r.manage_token,
    'venue', v.name, 'slug', v.slug, 'address', coalesce(v.settings->>'address', ''),
    'phone', coalesce(v.settings->>'phone', ''), 'reply_to', coalesce(v.settings->>'replyTo', ''),
    'accent', coalesce(nullif(v.settings->>'accent', ''), '#3b5bdb'), 'review_url', coalesce(v.settings->>'reviewUrl', ''),
    'duration', r.duration,
    -- extra per l'email: occasioni scelte dal cliente, sua nota, visite precedenti, nota del locale, posizione per il meteo
    'tags', coalesce((select array_agg(t) from unnest(r.tags) t
                      where t in ('Compleanno','Anniversario','Appuntamento','Cena di lavoro','Festa','Laurea','Proposta di matrimonio')), '{}'),
    'note', r.guest_note,
    'visits', (select count(*) from public.bk_reservations x where x.guest_id = r.guest_id and x.id <> r.id
               and x.status in ('seduta','conto','pagata','finita')),
    'policy', left(coalesce(v.settings->>'emailNote', ''), 200),
    'lat', v.settings->>'lat', 'lng', v.settings->>'lng')), '[]'::json) into v_out
  from public.bk_reservations r join public.bk_venues v on v.id = r.venue_id join public.bk_guests g on g.id = r.guest_id
  where r.id = any(v_ids);
  return v_out;
end;
$$;

create or replace function public.bk_job_email_unclaim(p_kind text, p_ids uuid[])
returns int language plpgsql volatile security definer
set search_path = public
as $$
begin
  if p_kind = 'confirm' then update public.bk_reservations set confirm_sent_at = null where id = any(p_ids);
  elsif p_kind = 'reminder' then update public.bk_reservations set reminder_sent_at = null where id = any(p_ids);
  elsif p_kind = 'review' then update public.bk_reservations set review_sent_at = null where id = any(p_ids);
  elsif p_kind = 'cancel' then update public.bk_reservations set cancel_sent_at = null where id = any(p_ids);
  end if;
  return coalesce(array_length(p_ids, 1), 0);
end;
$$;

-- ---------- Permessi ----------

revoke execute on function public.bk_is_venue_admin(uuid) from public, anon;
revoke execute on function public.bk_tables_free(uuid, date, int, int, uuid[], uuid) from public, anon, authenticated;
revoke execute on function public.bk_pick_tables(uuid, date, int, int, int, boolean, uuid) from public, anon, authenticated;
revoke execute on function public.bk_available_times(uuid, date, int) from public, anon, authenticated;
revoke execute on function public.bk_covers_in_slot(uuid, date, int, uuid) from public, anon, authenticated;
revoke execute on function public.bk_shift_at(uuid, date, int) from public, anon, authenticated;
revoke execute on function public.bk_create_venue(text, text) from public, anon;
revoke execute on function public.bk_suggest_tables(uuid, date, int, int, int, uuid) from public, anon;
revoke execute on function public.bk_guest_stats(uuid) from public, anon;
revoke execute on function public.bk_public_venue(text) from public;
revoke execute on function public.bk_public_times(text, date, int) from public;
revoke execute on function public.bk_public_book(text, date, int, int, text, text, text, text, text, text, text, text[], boolean) from public;
revoke execute on function public.bk_public_next(text, int, date) from public;
revoke execute on function public.bk_public_confirm(uuid) from public;
revoke execute on function public.bk_is_venue_staff(uuid) from public, anon;
revoke execute on function public.bk_join_venue(uuid, text) from public, anon;
revoke execute on function public.bk_push_register(uuid, text, text, text) from public, anon;
revoke execute on function public.bk_push_unregister(uuid, text) from public, anon;
revoke execute on function public.bk_push_count(uuid) from public, anon;
revoke execute on function public.bk_job_push() from public, anon, authenticated;
revoke execute on function public.bk_job_push_gone(text[]) from public, anon, authenticated;
revoke execute on function public.bk_job_email_claim(text, int) from public, anon, authenticated;
revoke execute on function public.bk_job_email_unclaim(text, uuid[]) from public, anon, authenticated;
revoke execute on function public.bk_public_manage(uuid) from public;
revoke execute on function public.bk_public_cancel(uuid) from public;

grant execute on function public.bk_is_venue_admin(uuid) to authenticated;
grant execute on function public.bk_create_venue(text, text) to authenticated;
grant execute on function public.bk_suggest_tables(uuid, date, int, int, int, uuid) to authenticated;
grant execute on function public.bk_guest_stats(uuid) to authenticated;
grant execute on function public.bk_public_venue(text) to anon, authenticated;
grant execute on function public.bk_public_times(text, date, int) to anon, authenticated;
grant execute on function public.bk_public_book(text, date, int, int, text, text, text, text, text, text, text, text[], boolean) to anon, authenticated;
grant execute on function public.bk_public_next(text, int, date) to anon, authenticated;
grant execute on function public.bk_public_confirm(uuid) to anon, authenticated;
grant execute on function public.bk_is_venue_staff(uuid) to authenticated;
grant execute on function public.bk_join_venue(uuid, text) to authenticated;
grant execute on function public.bk_push_register(uuid, text, text, text) to authenticated;
grant execute on function public.bk_push_unregister(uuid, text) to authenticated;
grant execute on function public.bk_push_count(uuid) to authenticated;
grant execute on function public.bk_job_push() to service_role;
grant execute on function public.bk_job_push_gone(text[]) to service_role;
grant execute on function public.bk_job_email_claim(text, int) to service_role;
grant execute on function public.bk_job_email_unclaim(text, uuid[]) to service_role;
grant execute on function public.bk_public_manage(uuid) to anon, authenticated;
grant execute on function public.bk_public_cancel(uuid) to anon, authenticated;

-- ---------- Controllo della piattaforma (solo per chi gestisce Book-in) ----------
-- Chi gestisce Book-in vede tutti i locali nella pagina «Tutti i locali» e riceve un'email per ogni locale nuovo.
-- Si imposta una volta dal SQL Editor (i dati personali non stanno in questo file):
--   insert into public.bk_platform_admins(user_id) select id from auth.users where email = '<tua email>';
--   insert into public.bk_platform(key, value) values ('admin_email', '<tua email>') on conflict (key) do update set value = excluded.value;
create table if not exists public.bk_platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
create table if not exists public.bk_platform (
  key   text primary key,
  value text not null default ''
);
alter table public.bk_platform_admins enable row level security;
alter table public.bk_platform enable row level security;
revoke all on public.bk_platform_admins from anon, authenticated;
revoke all on public.bk_platform from anon, authenticated;
alter table public.bk_venues add column if not exists notified_at timestamptz;
-- avvisi solo per i locali creati da adesso in poi
insert into public.bk_platform(key, value) values ('notify_since', now()::text) on conflict (key) do nothing;

create or replace function public.bk_is_platform_admin()
returns boolean language sql stable security definer
set search_path = public
as $$
  select exists (select 1 from public.bk_platform_admins where user_id = auth.uid());
$$;

-- tutti i locali (con titolare e attività) e gli account che non hanno ancora creato un locale
create or replace function public.bk_admin_overview()
returns json language plpgsql stable security definer
set search_path = public
as $$
begin
  if not public.bk_is_platform_admin() then raise exception 'non autorizzato'; end if;
  return json_build_object(
    'venues', coalesce((select json_agg(x order by x.created_at desc) from (
      select v.id, v.name, v.slug, v.active, v.created_at,
        (select string_agg(u.email, ', ') from public.org_admins a join auth.users u on u.id = a.user_id where a.org_id = v.org_id) as owner,
        (select count(*) from public.bk_tables t where t.venue_id = v.id) as tables,
        (select count(*) from public.bk_reservations r where r.venue_id = v.id and r.created_at > now() - interval '30 days') as res30,
        (select count(*) from public.bk_reservations r where r.venue_id = v.id and r.source = 'online' and r.created_at > now() - interval '30 days') as online30,
        (select max(r.created_at) from public.bk_reservations r where r.venue_id = v.id) as last_res,
        coalesce(v.settings->>'emailsOn', 'false') = 'true' as emails
      from public.bk_venues v) x), '[]'::json),
    'accounts', coalesce((select json_agg(y order by y.created_at desc) from (
      select u.email, u.created_at, u.last_sign_in_at from auth.users u
      where not coalesce(u.is_anonymous, false) and coalesce(u.email, '') <> ''
        and not exists (select 1 from public.org_admins a join public.bk_venues v on v.org_id = a.org_id where a.user_id = u.id)
      ) y), '[]'::json));
end;
$$;

-- sospendere / riattivare un locale: da sospeso la pagina di prenotazione e le email si fermano
create or replace function public.bk_admin_set_active(p_venue uuid, p_active boolean)
returns boolean language plpgsql volatile security definer
set search_path = public
as $$
begin
  if not public.bk_is_platform_admin() then raise exception 'non autorizzato'; end if;
  update public.bk_venues set active = p_active where id = p_venue;
  return found;
end;
$$;

-- per il cron: locali nuovi da segnalare a chi gestisce Book-in (ognuno una volta sola)
create or replace function public.bk_job_new_venues()
returns json language plpgsql volatile security definer
set search_path = public
as $$
declare v_to text; v_since timestamptz; v_ids uuid[]; v_out json;
begin
  v_to := (select value from public.bk_platform where key = 'admin_email');
  if coalesce(v_to, '') = '' then return '[]'::json; end if;
  v_since := coalesce(nullif((select value from public.bk_platform where key = 'notify_since'), '')::timestamptz, now());
  select array_agg(id) into v_ids from (
    select id from public.bk_venues where notified_at is null and created_at >= v_since
    order by created_at limit 20 for update skip locked) q;
  if v_ids is null then return '[]'::json; end if;
  update public.bk_venues set notified_at = now() where id = any(v_ids);
  select coalesce(json_agg(json_build_object('id', v.id, 'name', v.name, 'slug', v.slug, 'created_at', v.created_at, 'to', v_to,
    'owner', (select string_agg(u.email, ', ') from public.org_admins a join auth.users u on u.id = a.user_id where a.org_id = v.org_id))), '[]'::json)
    into v_out from public.bk_venues v where v.id = any(v_ids);
  return v_out;
end;
$$;

revoke execute on function public.bk_admin_overview() from public, anon;
revoke execute on function public.bk_admin_set_active(uuid, boolean) from public, anon;
revoke execute on function public.bk_job_new_venues() from public, anon, authenticated;
grant execute on function public.bk_is_platform_admin() to authenticated;
grant execute on function public.bk_admin_overview() to authenticated;
grant execute on function public.bk_admin_set_active(uuid, boolean) to authenticated;
grant execute on function public.bk_job_new_venues() to service_role;
