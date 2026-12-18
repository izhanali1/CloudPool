alter table public.cloudpool_devices
  add column if not exists device_key text;

update public.cloudpool_devices
  set device_key = id::text
  where device_key is null;

alter table public.cloudpool_devices
  alter column device_key set not null;

create unique index if not exists cloudpool_devices_user_device_key_idx
  on public.cloudpool_devices(user_id, device_key);
