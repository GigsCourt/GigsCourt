-- ============================================================
-- GigsCourt — initial schema
-- Chunk 1: extensions + core tables
-- ============================================================

create extension if not exists postgis with schema extensions;
create extension if not exists pg_trgm with schema extensions;

-- 1. Profiles (keyed by Firebase sub — text, not uuid)
create table if not exists public.profiles (
  user_id      text primary key,
  display_name text not null,
  avatar_url   text,
  created_at   timestamptz not null default now()
);

-- 2. Stores
create table if not exists public.stores (
  id                   uuid primary key default gen_random_uuid(),
  owner_id             text not null references public.profiles(user_id) on delete cascade,
  name                 text not null,
  description          text,
  address              text not null,
  location             extensions.geography(POINT) not null,
  cover_url            text,
  profile_photo_url    text,
  average_rating       numeric(3,2) not null default 0,
  rating_count         integer not null default 0,
  unique_view_count    integer not null default 0,
  unique_engaged_count integer not null default 0,
  is_accepting_clients boolean not null default true,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);

-- 3. Services catalog
create table if not exists public.services (
  id              uuid primary key default gen_random_uuid(),
  name            text not null,
  normalized_name text not null unique,
  provider_added  boolean not null default false,
  created_by      text references public.profiles(user_id),
  created_at      timestamptz not null default now()
);

-- 4. Service aliases (created by Admin merge)
create table if not exists public.service_aliases (
  id               uuid primary key default gen_random_uuid(),
  service_id       uuid not null references public.services(id) on delete cascade,
  alias            text not null,
  normalized_alias text not null unique,
  created_at       timestamptz not null default now()
);

-- 5. Store ↔ service join
create table if not exists public.store_services (
  store_id   uuid not null references public.stores(id) on delete cascade,
  service_id uuid not null references public.services(id) on delete cascade,
  primary key (store_id, service_id)
);

-- ============================================================
-- Chunk 2: remaining tables
-- ============================================================

-- 6. Ratings (append-only thread; multiple rows per client per store)
create table if not exists public.ratings (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references public.stores(id) on delete cascade,
  client_id  text not null references public.profiles(user_id) on delete cascade,
  rating     smallint not null check (rating between 1 and 5),
  review     text,
  created_at timestamptz not null default now()
);

-- 7. Current rating per client per store (feeds the average)
create table if not exists public.store_current_ratings (
  store_id   uuid not null references public.stores(id) on delete cascade,
  client_id  text not null references public.profiles(user_id) on delete cascade,
  rating     smallint not null check (rating between 1 and 5),
  updated_at timestamptz not null default now(),
  primary key (store_id, client_id)
);

-- 8. Provider replies to reviews
create table if not exists public.review_replies (
  id          uuid primary key default gen_random_uuid(),
  rating_id   uuid not null unique references public.ratings(id) on delete cascade,
  provider_id text not null references public.profiles(user_id) on delete cascade,
  body        text not null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- 9. Store views (analytics only — not the gate)
create table if not exists public.store_views (
  store_id        uuid not null references public.stores(id) on delete cascade,
  viewer_id       text not null references public.profiles(user_id) on delete cascade,
  first_viewed_at timestamptz not null default now(),
  primary key (store_id, viewer_id)
);

-- 10. Store engagements (chat or call — the gate counter)
create table if not exists public.store_engagements (
  store_id         uuid not null references public.stores(id) on delete cascade,
  client_id        text not null references public.profiles(user_id) on delete cascade,
  did_chat         boolean not null default false,
  did_call         boolean not null default false,
  first_engaged_at timestamptz not null default now(),
  primary key (store_id, client_id)
);

-- 11. Store media (portfolio)
create table if not exists public.store_media (
  id         uuid primary key default gen_random_uuid(),
  store_id   uuid not null references public.stores(id) on delete cascade,
  type       text not null check (type in ('image','video')),
  r2_key     text not null,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

-- 12. Store contact (phone — RLS-protected separately)
create table if not exists public.store_contact (
  store_id uuid primary key references public.stores(id) on delete cascade,
  phone    text not null
);

-- 13. Subscriptions
create table if not exists public.store_subscriptions (
  store_id           uuid primary key references public.stores(id) on delete cascade,
  status             text not null default 'inactive'
                     check (status in ('active','past_due','canceled','inactive')),
  plan               text check (plan in ('monthly','yearly')),
  current_period_end timestamptz,
  paystack_reference text,
  updated_at         timestamptz not null default now()
);

-- 14. Conversations mirror (rating gate + chat list)
create table if not exists public.conversations (
  id         text primary key,
  store_id   uuid not null references public.stores(id) on delete cascade,
  client_id  text not null references public.profiles(user_id) on delete cascade,
  created_at timestamptz not null default now()
);

-- 15. Notifications
create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    text not null references public.profiles(user_id) on delete cascade,
  type       text not null,
  title      text not null,
  body       text,
  data       jsonb,
  seen_at    timestamptz,
  created_at timestamptz not null default now()
);

-- 16. App settings (singleton row)
create table if not exists public.app_settings (
  id                   integer primary key default 1 check (id = 1),
  early_access         boolean not null default true,
  signup_count         integer not null default 0,
  early_access_ends_at timestamptz,
  gate_enabled         boolean not null default false
);

-- 17. Admin allowlist
create table if not exists public.admin_emails (
  email text primary key
);

-- ============================================================
-- Chunk 3: indexes
-- ============================================================

-- Spatial index — powers the home-page distance sort
create index if not exists stores_location_gist_idx
  on public.stores using GIST (location);

-- Store tab: load the owner's own store
create index if not exists stores_owner_idx
  on public.stores (owner_id);

-- Rating tiebreaker + admin top-stores queries
create index if not exists stores_rating_idx
  on public.stores (average_rating desc, rating_count desc);

-- Search: find stores offering a given service
create index if not exists store_services_service_idx
  on public.store_services (service_id, store_id);

-- Rating thread: one client's history with a store, newest first
create index if not exists ratings_store_client_idx
  on public.ratings (store_id, client_id, created_at desc);

-- Trigram search on service names (pg_trgm lives in extensions schema)
create index if not exists services_name_trgm_idx
  on public.services using gin (name extensions.gin_trgm_ops);

-- Trigram search on aliases (e.g. "barbing" → Barber)
create index if not exists service_aliases_alias_trgm_idx
  on public.service_aliases using gin (alias extensions.gin_trgm_ops);

-- Chat list: conversations by client, and provider-side lookup by store
create index if not exists conversations_client_idx
  on public.conversations (client_id);

create index if not exists conversations_store_idx
  on public.conversations (store_id);

-- Notifications: newest first per user
create index if not exists notifications_user_idx
  on public.notifications (user_id, created_at desc);

-- Store portfolio: media ordered per store
create index if not exists store_media_store_idx
  on public.store_media (store_id, sort_order);


-- ============================================================
-- Chunk 4: nearby_stores RPC
-- Cursor pagination (keyset) + frozen origin + as-of snapshot.
-- Distance is the primary sort key. A farther store can never
-- appear before a closer one.
-- ============================================================

create or replace function public.nearby_stores(
  client_lat   double precision default null,
  client_lng   double precision default null,
  page_limit   integer default 20,
  search_query text default null,
  cursor       text default null
)
returns jsonb
language plpgsql
stable
as $$
declare
  v_lat        double precision;
  v_lng        double precision;
  v_as_of      timestamptz;
  v_last_d     double precision;
  v_last_r     numeric;
  v_last_c     integer;
  v_last_id    uuid;
  v_has_cursor boolean;
  v_limit      integer;
  v_origin     extensions.geography;
  v_rows       jsonb := '[]'::jsonb;
  v_next_cursor text := null;
  v_count      integer := 0;
  v_rec        record;
  v_last_row   jsonb;
  v_raw        jsonb;
  v_query      text;
begin
  v_limit := greatest(1, least(coalesce(page_limit, 20), 50));

  v_query := nullif(trim(coalesce(search_query, '')), '');
  if v_query is not null then
    v_query := '%' || v_query || '%';
  end if;

  if cursor is not null and length(cursor) > 0 then
    begin
      v_raw := convert_from(decode(cursor, 'base64'), 'utf8')::jsonb;
      if not (
        v_raw ? 'lat' and v_raw ? 'lng' and v_raw ? 't'
        and v_raw ? 'd' and v_raw ? 'r' and v_raw ? 'c' and v_raw ? 'id'
      ) then
        raise exception 'INVALID_CURSOR' using errcode = '22023';
      end if;
      v_lat     := (v_raw ->> 'lat')::double precision;
      v_lng     := (v_raw ->> 'lng')::double precision;
      v_as_of   := (v_raw ->> 't')::timestamptz;
      v_last_d  := (v_raw ->> 'd')::double precision;
      v_last_r  := (v_raw ->> 'r')::numeric;
      v_last_c  := (v_raw ->> 'c')::integer;
      v_last_id := (v_raw ->> 'id')::uuid;
      v_has_cursor := true;
    exception when others then
      raise exception 'INVALID_CURSOR' using errcode = '22023';
    end;
  else
    if client_lat is null or client_lng is null then
      raise exception 'LOCATION_REQUIRED' using errcode = '22023';
    end if;
    if client_lat < -90 or client_lat > 90 or client_lng < -180 or client_lng > 180 then
      raise exception 'INVALID_COORDINATES' using errcode = '22023';
    end if;
    v_lat := client_lat;
    v_lng := client_lng;
    v_as_of := now();
    v_has_cursor := false;
  end if;

  v_origin := extensions.st_setsrid(
    extensions.st_makepoint(v_lng, v_lat), 4326
  )::extensions.geography;

  for v_rec in
    select
      s.id,
      s.name,
      s.profile_photo_url,
      s.average_rating,
      s.rating_count,
      s.is_accepting_clients,
      (s.location <-> v_origin) as distance_meters
    from public.stores s
    where s.created_at <= v_as_of
      and (
        not v_has_cursor
        or (s.location <-> v_origin) > v_last_d
        or ((s.location <-> v_origin) = v_last_d and s.average_rating < v_last_r)
        or ((s.location <-> v_origin) = v_last_d and s.average_rating = v_last_r and s.rating_count < v_last_c)
        or ((s.location <-> v_origin) = v_last_d and s.average_rating = v_last_r and s.rating_count = v_last_c and s.id > v_last_id)
      )
      and (
        v_query is null
        or exists (
          select 1
          from public.store_services ss
          join public.services sv on sv.id = ss.service_id
          left join public.service_aliases sa on sa.service_id = sv.id
          where ss.store_id = s.id
            and (sv.name ilike v_query or sa.alias ilike v_query)
        )
      )
    order by (s.location <-> v_origin), s.average_rating desc, s.rating_count desc, s.id asc
    limit v_limit + 1
  loop
    v_count := v_count + 1;
    if v_count <= v_limit then
      v_rows := v_rows || jsonb_build_object(
        'id',                   v_rec.id,
        'name',                 v_rec.name,
        'profile_photo_url',    v_rec.profile_photo_url,
        'average_rating',       v_rec.average_rating,
        'rating_count',         v_rec.rating_count,
        'is_accepting_clients', v_rec.is_accepting_clients,
        'distance_meters',      v_rec.distance_meters
      );
      v_last_row := jsonb_build_object(
        'd',  v_rec.distance_meters,
        'r',  v_rec.average_rating,
        'c',  v_rec.rating_count,
        'id', v_rec.id
      );
    end if;
  end loop;

  if v_count > v_limit and v_last_row is not null then
    v_next_cursor := replace(
      encode(
        convert_to(
          jsonb_build_object(
            'lat', v_lat,
            'lng', v_lng,
            't',   v_as_of,
            'd',   v_last_row -> 'd',
            'r',   v_last_row -> 'r',
            'c',   v_last_row -> 'c',
            'id',  v_last_row -> 'id'
          )::text,
          'utf8'
        ),
        'base64'
      ),
      E'\n', ''
    );
  end if;

  return jsonb_build_object(
    'rows',        v_rows,
    'next_cursor', v_next_cursor
  );
end;
$$;

revoke all on function public.nearby_stores(double precision, double precision, integer, text, text) from public;
grant execute on function public.nearby_stores(double precision, double precision, integer, text, text) to authenticated, service_role;


-- ============================================================
-- Chunk 5: trigger functions and triggers
-- ============================================================

-- 1. Recalculate whether a store is accepting clients
create or replace function public.recalculate_accepting(p_store_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_gate       boolean;
  v_sub_active boolean;
  v_engaged    integer;
begin
  select coalesce(gate_enabled, false)
    into v_gate
    from public.app_settings
   where id = 1;
  v_gate := coalesce(v_gate, false);

  select exists (
    select 1
      from public.store_subscriptions
     where store_id = p_store_id
       and status = 'active'
       and (current_period_end is null or current_period_end > now())
  ) into v_sub_active;

  select coalesce(unique_engaged_count, 0)
    into v_engaged
    from public.stores
   where id = p_store_id;

  update public.stores
     set is_accepting_clients = (not v_gate) or v_sub_active or v_engaged < 10
   where id = p_store_id;
end;
$$;

-- 2. Rating insert -> upsert current rating -> recompute average + unique count
create or replace function public.refresh_store_rating()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_store_id uuid := new.store_id;
begin
  insert into public.store_current_ratings (store_id, client_id, rating, updated_at)
  values (v_store_id, new.client_id, new.rating, now())
  on conflict (store_id, client_id)
  do update set rating = excluded.rating,
                updated_at = now();

  update public.stores
     set average_rating = coalesce((
           select round(avg(rating)::numeric, 2)
             from public.store_current_ratings
            where store_id = v_store_id
         ), 0),
         rating_count = (
           select count(*)
             from public.store_current_ratings
            where store_id = v_store_id
         )
   where id = v_store_id;

  return null;
end;
$$;

-- 3. Store view insert -> increment capped view counter (analytics only)
create or replace function public.increment_view_count()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores
     set unique_view_count = unique_view_count + 1
   where id = new.store_id
     and unique_view_count < 10
     and owner_id <> new.viewer_id;

  return null;
end;
$$;

-- 4. Engagement insert -> increment engaged counter -> recalc accepting
create or replace function public.increment_engagement_count()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.stores
     set unique_engaged_count = unique_engaged_count + 1
   where id = new.store_id;

  perform public.recalculate_accepting(new.store_id);
  return null;
end;
$$;

-- 5. Subscription change -> recalc accepting
create or replace function public.sync_accepting_clients()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.recalculate_accepting(new.store_id);
  return null;
end;
$$;

-- 6. Profile insert -> increment signup counter
create or replace function public.increment_signup_count()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.app_settings
     set signup_count = signup_count + 1
   where id = 1;

  return null;
end;
$$;

-- Triggers

drop trigger if exists ratings_refresh_store on public.ratings;
create trigger ratings_refresh_store
  after insert on public.ratings
  for each row execute function public.refresh_store_rating();

drop trigger if exists store_views_increment on public.store_views;
create trigger store_views_increment
  after insert on public.store_views
  for each row execute function public.increment_view_count();

drop trigger if exists store_engagements_increment on public.store_engagements;
create trigger store_engagements_increment
  after insert on public.store_engagements
  for each row execute function public.increment_engagement_count();

drop trigger if exists subscriptions_sync_store on public.store_subscriptions;
create trigger subscriptions_sync_store
  after insert or update on public.store_subscriptions
  for each row execute function public.sync_accepting_clients();

drop trigger if exists profiles_increment_signup on public.profiles;
create trigger profiles_increment_signup
  after insert on public.profiles
  for each row execute function public.increment_signup_count();

-- ============================================================
-- Chunk 6: auth helpers + enable RLS + core policies
-- ============================================================

-- Helper: current Firebase user id (text, from JWT sub)
create or replace function public.current_user_id()
returns text
language sql
stable
as $$
  select nullif(auth.jwt() ->> 'sub', '');
$$;

-- Helper: admin check (security definer so it can read admin_emails
-- without triggering RLS recursion on that table)
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.admin_emails a
     where lower(a.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

revoke all on function public.current_user_id() from public;
grant execute on function public.current_user_id() to authenticated, service_role;

revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated, service_role;

-- Enable RLS on every table
alter table public.profiles               enable row level security;
alter table public.stores                 enable row level security;
alter table public.services               enable row level security;
alter table public.service_aliases        enable row level security;
alter table public.store_services         enable row level security;
alter table public.ratings                enable row level security;
alter table public.store_current_ratings  enable row level security;
alter table public.review_replies         enable row level security;
alter table public.store_views            enable row level security;
alter table public.store_engagements      enable row level security;
alter table public.store_media            enable row level security;
alter table public.store_contact          enable row level security;
alter table public.store_subscriptions    enable row level security;
alter table public.conversations          enable row level security;
alter table public.notifications          enable row level security;
alter table public.app_settings           enable row level security;
alter table public.admin_emails           enable row level security;

-- ---------- profiles ----------
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles
  for select to authenticated using (true);

drop policy if exists profiles_insert_own on public.profiles;
create policy profiles_insert_own on public.profiles
  for insert to authenticated
  with check (user_id = public.current_user_id());

drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
  for update to authenticated
  using (user_id = public.current_user_id())
  with check (user_id = public.current_user_id());

-- ---------- stores ----------
drop policy if exists stores_read on public.stores;
create policy stores_read on public.stores
  for select to authenticated using (true);

drop policy if exists stores_insert_own on public.stores;
create policy stores_insert_own on public.stores
  for insert to authenticated
  with check (owner_id = public.current_user_id());

drop policy if exists stores_update_own on public.stores;
create policy stores_update_own on public.stores
  for update to authenticated
  using (owner_id = public.current_user_id())
  with check (owner_id = public.current_user_id());

-- ---------- services ----------
drop policy if exists services_read on public.services;
create policy services_read on public.services
  for select to authenticated using (true);

drop policy if exists services_insert on public.services;
create policy services_insert on public.services
  for insert to authenticated
  with check (true);

-- ---------- service_aliases ----------
drop policy if exists aliases_read on public.service_aliases;
create policy aliases_read on public.service_aliases
  for select to authenticated using (true);

drop policy if exists aliases_admin_write on public.service_aliases;
create policy aliases_admin_write on public.service_aliases
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ---------- store_services ----------
drop policy if exists store_services_read on public.store_services;
create policy store_services_read on public.store_services
  for select to authenticated using (true);

drop policy if exists store_services_insert_own on public.store_services;
create policy store_services_insert_own on public.store_services
  for insert to authenticated
  with check (
    exists (
      select 1 from public.stores s
       where s.id = store_id
         and s.owner_id = public.current_user_id()
    )
  );

drop policy if exists store_services_delete_own on public.store_services;
create policy store_services_delete_own on public.store_services
  for delete to authenticated
  using (
    exists (
      select 1 from public.stores s
       where s.id = store_id
         and s.owner_id = public.current_user_id()
    )
  );


-- ============================================================
-- Chunk 7: remaining RLS policies
-- ============================================================

-- ---------- ratings (append-only; must have chatted or called) ----------
drop policy if exists ratings_read on public.ratings;
create policy ratings_read on public.ratings
  for select to authenticated using (true);

drop policy if exists ratings_insert_own on public.ratings;
create policy ratings_insert_own on public.ratings
  for insert to authenticated
  with check (
    client_id = public.current_user_id()
    and exists (
      select 1 from public.store_engagements e
       where e.store_id = ratings.store_id
         and e.client_id = ratings.client_id
         and (e.did_chat = true or e.did_call = true)
    )
  );

-- ---------- store_current_ratings (read all; written by trigger) ----------
drop policy if exists current_ratings_read on public.store_current_ratings;
create policy current_ratings_read on public.store_current_ratings
  for select to authenticated using (true);

-- ---------- review_replies ----------
drop policy if exists replies_read on public.review_replies;
create policy replies_read on public.review_replies
  for select to authenticated using (true);

drop policy if exists replies_insert_own on public.review_replies;
create policy replies_insert_own on public.review_replies
  for insert to authenticated
  with check (
    provider_id = public.current_user_id()
    and exists (
      select 1 from public.ratings r
      join public.stores s on s.id = r.store_id
       where r.id = review_replies.rating_id
         and s.owner_id = public.current_user_id()
    )
  );

drop policy if exists replies_update_own on public.review_replies;
create policy replies_update_own on public.review_replies
  for update to authenticated
  using (
    provider_id = public.current_user_id()
    and exists (
      select 1 from public.ratings r
      join public.stores s on s.id = r.store_id
       where r.id = review_replies.rating_id
         and s.owner_id = public.current_user_id()
    )
  )
  with check (
    provider_id = public.current_user_id()
    and exists (
      select 1 from public.ratings r
      join public.stores s on s.id = r.store_id
       where r.id = review_replies.rating_id
         and s.owner_id = public.current_user_id()
    )
  );

-- ---------- store_views (analytics; owner self-view excluded) ----------
drop policy if exists views_insert_own on public.store_views;
create policy views_insert_own on public.store_views
  for insert to authenticated
  with check (
    viewer_id = public.current_user_id()
    and exists (
      select 1 from public.stores s
       where s.id = store_views.store_id
         and s.owner_id <> public.current_user_id()
    )
  );

drop policy if exists views_read_owner on public.store_views;
create policy views_read_owner on public.store_views
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.stores s
       where s.id = store_views.store_id
         and s.owner_id = public.current_user_id()
    )
  );

-- ---------- store_engagements (chat/call gate counter) ----------
drop policy if exists engagements_insert_own on public.store_engagements;
create policy engagements_insert_own on public.store_engagements
  for insert to authenticated
  with check (
    client_id = public.current_user_id()
    and exists (
      select 1 from public.stores s
       where s.id = store_engagements.store_id
         and s.owner_id <> public.current_user_id()
    )
  );

drop policy if exists engagements_read_owner on public.store_engagements;
create policy engagements_read_owner on public.store_engagements
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.stores s
       where s.id = store_engagements.store_id
         and s.owner_id = public.current_user_id()
    )
  );

-- ---------- store_media ----------
drop policy if exists media_read on public.store_media;
create policy media_read on public.store_media
  for select to authenticated using (true);

drop policy if exists media_write_own on public.store_media;
create policy media_write_own on public.store_media
  for all to authenticated
  using (
    exists (
      select 1 from public.stores s
       where s.id = store_media.store_id
         and s.owner_id = public.current_user_id()
    )
  )
  with check (
    exists (
      select 1 from public.stores s
       where s.id = store_media.store_id
         and s.owner_id = public.current_user_id()
    )
  );

-- ---------- store_contact ----------
-- Direct reads: owner, admin, or an engaged client while the store is accepting.
-- Call button for any viewer goes through the rate-limited request_call Edge Function.
drop policy if exists contact_read on public.store_contact;
create policy contact_read on public.store_contact
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.stores s
       where s.id = store_contact.store_id
         and s.owner_id = public.current_user_id()
    )
    or (
      exists (
        select 1 from public.stores s
         where s.id = store_contact.store_id
           and s.is_accepting_clients = true
      )
      and exists (
        select 1 from public.store_engagements e
         where e.store_id = store_contact.store_id
           and e.client_id = public.current_user_id()
      )
    )
  );

drop policy if exists contact_write_own on public.store_contact;
create policy contact_write_own on public.store_contact
  for all to authenticated
  using (
    exists (
      select 1 from public.stores s
       where s.id = store_contact.store_id
         and s.owner_id = public.current_user_id()
    )
  )
  with check (
    exists (
      select 1 from public.stores s
       where s.id = store_contact.store_id
         and s.owner_id = public.current_user_id()
    )
  );

-- ---------- store_subscriptions (service-role writes only) ----------
drop policy if exists subscriptions_read_own on public.store_subscriptions;
create policy subscriptions_read_own on public.store_subscriptions
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.stores s
       where s.id = store_subscriptions.store_id
         and s.owner_id = public.current_user_id()
    )
  );

-- ---------- conversations ----------
drop policy if exists conversations_read on public.conversations;
create policy conversations_read on public.conversations
  for select to authenticated
  using (
    client_id = public.current_user_id()
    or exists (
      select 1 from public.stores s
       where s.id = conversations.store_id
         and s.owner_id = public.current_user_id()
    )
  );

drop policy if exists conversations_insert on public.conversations;
create policy conversations_insert on public.conversations
  for insert to authenticated
  with check (client_id = public.current_user_id());

-- ---------- notifications ----------
drop policy if exists notifications_read_own on public.notifications;
create policy notifications_read_own on public.notifications
  for select to authenticated
  using (user_id = public.current_user_id());

drop policy if exists notifications_update_own on public.notifications;
create policy notifications_update_own on public.notifications
  for update to authenticated
  using (user_id = public.current_user_id())
  with check (user_id = public.current_user_id());

-- ---------- app_settings (read all; write service-role only) ----------
drop policy if exists settings_read on public.app_settings;
create policy settings_read on public.app_settings
  for select to authenticated using (true);

-- ---------- admin_emails (admin read only; write via SQL/service-role) ----------
drop policy if exists admin_emails_read on public.admin_emails;
create policy admin_emails_read on public.admin_emails
  for select to authenticated
  using (public.is_admin());


-- ============================================================
-- Chunk 8: seed data
-- ============================================================

-- App settings singleton (early access on, gate off)
insert into public.app_settings (id, early_access, signup_count, gate_enabled)
values (1, true, 0, false)
on conflict (id) do nothing;

-- Admin allowlist — you
insert into public.admin_emails (email)
values ('gigscourt@gmail.com')
on conflict (email) do nothing;

-- Seed services catalog
insert into public.services (name, normalized_name)
values
  ('Barber',          'barber'),
  ('Hairstylist',     'hairstylist'),
  ('Nail Tech',       'nail tech'),
  ('Tailor',          'tailor'),
  ('Makeup Artist',   'makeup artist'),
  ('Photographer',    'photographer'),
  ('Caterer',         'caterer'),
  ('Cleaner',         'cleaner'),
  ('Plumber',         'plumber'),
  ('Electrician',     'electrician'),
  ('Mechanic',        'mechanic'),
  ('Tutor',           'tutor')
on conflict (normalized_name) do nothing;


-- ============================================================
-- Chunk 9: email verification enforcement
-- Restrictive policy on every table: unverified Firebase tokens
-- get no access, regardless of other policies.
-- ============================================================

create or replace function public.is_email_verified()
returns boolean
language sql
stable
as $$
  select coalesce((auth.jwt() ->> 'email_verified')::boolean, false);
$$;

revoke all on function public.is_email_verified() from public;
grant execute on function public.is_email_verified() to authenticated, service_role;

do $$
declare
  tbl text;
begin
  for tbl in
    select tablename
      from pg_tables
     where schemaname = 'public'
       and tablename in (
         'profiles','stores','services','service_aliases','store_services',
         'ratings','store_current_ratings','review_replies','store_views',
         'store_engagements','store_media','store_contact','store_subscriptions',
         'conversations','notifications','app_settings','admin_emails'
       )
  loop
    execute format('drop policy if exists require_verified_email on public.%I', tbl);
    execute format(
      'create policy require_verified_email on public.%I as restrictive for all to authenticated using (public.is_email_verified()) with check (public.is_email_verified())',
      tbl
    );
  end loop;
end $$;
