-- CloudPool account sync and device registry. OAuth access and refresh tokens
-- must never be stored in these client-readable tables.
create table if not exists public.cloudpool_sync_snapshots (
  user_id uuid not null references auth.users(id) on delete cascade,
  snapshot_key text not null,
  payload jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id, snapshot_key)
);

alter table public.cloudpool_sync_snapshots enable row level security;
create policy "Users manage their own sync snapshots"
  on public.cloudpool_sync_snapshots
  for all using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create table if not exists public.cloudpool_devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  device_key text not null,
  device_name text not null,
  platform text not null,
  trusted_at timestamptz,
  last_seen_at timestamptz not null default now(),
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);

create unique index if not exists cloudpool_devices_user_device_key_idx
  on public.cloudpool_devices(user_id, device_key);
create index if not exists cloudpool_devices_user_id_idx
  on public.cloudpool_devices(user_id);
alter table public.cloudpool_devices enable row level security;
create policy "Users manage their own devices"
  on public.cloudpool_devices
  for all using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create table if not exists public.cloudpool_audit_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  action text not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists cloudpool_audit_events_user_created_idx
  on public.cloudpool_audit_events(user_id, created_at desc);
alter table public.cloudpool_audit_events enable row level security;
create policy "Users read their own audit events"
  on public.cloudpool_audit_events
  for select using (auth.uid() = user_id);
create policy "Users insert their own audit events"
  on public.cloudpool_audit_events
  for insert with check (auth.uid() = user_id);

create table if not exists public.cloudpool_vault_manifests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  manifest jsonb not null,
  encrypted_snapshot_ref text,
  created_at timestamptz not null default now()
);

create index if not exists cloudpool_vault_manifests_user_created_idx
  on public.cloudpool_vault_manifests(user_id, created_at desc);
alter table public.cloudpool_vault_manifests enable row level security;
create policy "Users manage their own vault manifests"
  on public.cloudpool_vault_manifests
  for all using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create table if not exists public.cloudpool_provider_tokens (
  user_id uuid not null references auth.users(id) on delete cascade,
  provider text not null,
  account_id text not null,
  encrypted_payload text not null,
  nonce text not null,
  updated_at timestamptz not null default now(),
  primary key (user_id, provider, account_id)
);

alter table public.cloudpool_provider_tokens enable row level security;
-- Intentionally no client policies. Only the provider-token-vault Edge Function
-- uses the service role after validating the caller's user JWT.
