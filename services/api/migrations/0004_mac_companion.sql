-- Macs join an account as companion devices (ADR 0023). They receive pushes
-- through APNs and can show routines, but never become the primary phone:
-- a closed laptop cannot be relied on to wake anyone.
alter table devices drop constraint devices_platform_check;
alter table devices add constraint devices_platform_check check (platform in ('ios', 'android', 'macos'));

create function primary_device_is_a_phone() returns trigger language plpgsql as $$
begin
  if new.primary_device_id is not null
     and exists (select 1 from devices where id = new.primary_device_id and platform = 'macos') then
    raise exception 'a Mac cannot be the primary device' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create trigger users_primary_device_is_a_phone
  before insert or update of primary_device_id on users
  for each row execute function primary_device_is_a_phone();
