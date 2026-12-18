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
-- Deliberately no authenticated-client policies. Only the JWT-validating
-- provider-token-vault Edge Function writes and deletes token ciphertext.
