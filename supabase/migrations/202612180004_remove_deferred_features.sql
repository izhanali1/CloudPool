-- Keep the deployed migration history intact while removing features outside
-- CloudPool's initial storage manager scope.
drop table if exists public.cloudpool_devices cascade;
drop table if exists public.cloudpool_audit_events cascade;
drop table if exists public.cloudpool_vault_manifests cascade;
