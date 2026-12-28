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
