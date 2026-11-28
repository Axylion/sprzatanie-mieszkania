\set ON_ERROR_STOP on
-- Run only in a disposable PostgreSQL 17 database restored from the F1 baseline.
do $$
begin
  if current_setting('listen_addresses') <> '' or exists (select from g19_private.devices) then
    raise exception 'Expected an empty local-only baseline';
  end if;
end;
$$;
begin;
create function pg_temp.check_result(ok boolean, label text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'FAIL: %', label; end if;
  raise notice 'PASS: %', label;
end;
$$;

select pg_temp.check_result(
  not exists(select from g19_private.duty_reminder('2026-12-11 12:59:59Z'))
  and (select (duty_room,saturday,due_at) = (1,date '2026-12-12',timestamptz '2026-12-11 13:00Z')
       from g19_private.duty_reminder('2026-12-11 13:00Z'))
  and (select duty_room = 4 from g19_private.duty_reminder('2026-12-04 13:00Z'))
  and exists(select from g19_private.duty_reminder('2026-12-11 22:59:59Z'))
  and not exists(select from g19_private.duty_reminder('2026-12-11 23:00Z')),
  'Warsaw start, room rotation and midnight boundary');
select pg_temp.check_result(
  (select due_at = '2026-03-27 13:00Z' from g19_private.duty_reminder('2026-03-27 13:00Z'))
  and (select due_at = '2026-04-03 12:00Z' from g19_private.duty_reminder('2026-04-03 12:00Z'))
  and (select due_at = '2026-10-23 12:00Z' from g19_private.duty_reminder('2026-10-23 12:00Z'))
  and (select due_at = '2026-10-30 13:00Z' from g19_private.duty_reminder('2026-10-30 13:00Z')),
  'spring and autumn DST');

-- Preserve the real calculation and substitute only its input clock during tick.
alter function g19_private.duty_reminder(timestamptz) rename to duty_reminder_fixture_original;
create function g19_private.duty_reminder(p_now timestamptz)
returns table(duty_room integer, saturday date, due_at timestamptz)
language sql stable as $$
  select * from g19_private.duty_reminder_fixture_original(current_setting('fixture.time')::timestamptz)
$$;
insert into g19_private.rooms(room) select generate_series(1,4);
with periods as (insert into g19_private.private_periods(room) select room from g19_private.rooms returning room,id)
insert into g19_private.private_current_period(room,period_id) select room,id from periods;
set local fixture.time = '2026-12-11 13:00Z';
select public.g19_db_notification_tick(true);
select pg_temp.check_result(not exists(select from g19_private.notification_inbox), 'free room');

update g19_private.rooms set occupied = true where room = 1;
insert into g19_private.devices(id,room,generation,token_hash,device_kind)
select ('00000000-0000-0000-0000-00000000000' || n)::uuid,room,generation,decode(repeat('0'||n,32),'hex'),kind
from g19_private.rooms cross join (values (1,'computer'),(2,'phone')) v(n,kind) where room=1 and n=1;
select public.g19_db_notification_tick(false);
set local fixture.time = '2026-12-11 12:59:59Z';
select public.g19_db_notification_tick(true);
select pg_temp.check_result(not exists(select from g19_private.notification_inbox), 'flag disabled and no premature tick');
set local fixture.time = '2026-12-11 13:00Z';
select public.g19_db_notification_tick(true);
select pg_temp.check_result((select count(*)=1 from g19_private.notification_inbox)
  and public.g19_push_take()='[]', 'one registration and no subscription');
insert into g19_private.devices(id,room,generation,token_hash,device_kind)
select '00000000-0000-0000-0000-000000000002',room,generation,decode(repeat('02',32),'hex'),'phone'
from g19_private.rooms where room=1;
insert into g19_private.push_subscriptions(device_id,endpoint,p256dh,auth,categories,enabled_at)
select id,'https://fcm.googleapis.com/fcm/send/synthetic-'||device_kind,'synthetic','synthetic',
  case when device_kind='phone' then array['messages'] else array['duties'] end, now()-interval '1 hour'
from g19_private.devices;
select public.g19_db_notification_tick(true);
select public.g19_db_notification_tick(true);
create temporary table claimed as select value as item from jsonb_array_elements(public.g19_push_take());
select pg_temp.check_result((select count(*)=2 from g19_private.notification_inbox)
  and (select count(*)=1 and bool_and(item->>'duty_saturday'='2026-12-12' and item->>'target'='#calendar-title') from claimed)
  and public.g19_push_take()='[]', 'two devices, disabled category, deduplication and active lease');
select public.g19_push_finish((item->>'id')::bigint,(item->>'lease')::uuid,'retry') from claimed;
select pg_temp.check_result(public.g19_push_take()='[]', 'transient failure observes backoff');
update g19_private.push_delivery set next_attempt_at=now()-interval '1 second';
update g19_private.push_subscriptions set categories=array['duties'];
create temporary table retried as select value as item from jsonb_array_elements(public.g19_push_take());
select pg_temp.check_result((select count(*)=2 from retried)
  and (select max(attempts)=2 from g19_private.push_delivery), 'retry and two eligible subscriptions');
select public.g19_push_finish((item->>'id')::bigint,(item->>'lease')::uuid,'sent')
from retried where item->>'endpoint' like '%computer';
-- Simulate provider acceptance followed by loss of the outcome write for the phone.
update g19_private.push_delivery set next_attempt_at=now()-interval '1 second' where not finished;
create temporary table expired as select value as item from jsonb_array_elements(public.g19_push_take());
select pg_temp.check_result((select count(*)=1 and bool_and(item->>'endpoint' like '%phone') from expired),
  'successful computer never reclaimed; lost finish can resend to phone');
select public.g19_push_finish((item->>'id')::bigint,(item->>'lease')::uuid,'gone') from expired;
select pg_temp.check_result((select count(*)=1 and bool_and(endpoint like '%computer') from g19_private.push_subscriptions)
  and public.g19_push_take()='[]', 'invalid endpoint removed selectively and no further sends');
create temporary table old_period as select period_id from g19_private.private_current_period where room=1;
update g19_private.rooms set occupied=false, generation=generation+1 where room=1;
select public.g19_db_notification_tick(true);
select pg_temp.check_result((select period_id<>(select period_id from old_period)
  from g19_private.private_current_period where room=1) and public.g19_push_take()='[]', 'released room and rotated period');
update g19_private.rooms set occupied=true where room=1;
insert into g19_private.devices(id,room,generation,token_hash,device_kind)
select '00000000-0000-0000-0000-000000000003',room,generation,decode(repeat('03',32),'hex'),'computer'
from g19_private.rooms where room=1;
select public.g19_db_notification_tick(true);
select pg_temp.check_result((select count(*)=3 from g19_private.notification_inbox)
  and public.g19_push_take()='[]', 'new period uses only new registration, still no subscription');
rollback;
