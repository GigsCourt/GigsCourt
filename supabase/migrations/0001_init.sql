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
