-- The inbox is a projection. Delivery and the original inbox rows remain intact.
create table g19_private.general_read_cursors (
  room smallint not null,
  generation integer not null,
  last_id bigint not null check (last_id > 0),
  primary key (room, generation)
);

create table g19_private.notification_group_ack (
  device_id uuid not null references g19_private.devices(id) on delete cascade,
  thread text not null,
  through_id bigint not null check (through_id > 0),
  primary key (device_id, thread)
);

alter table g19_private.general_read_cursors enable row level security;
alter table g19_private.notification_group_ack enable row level security;
revoke all on g19_private.general_read_cursors, g19_private.notification_group_ack from public, anon, authenticated, service_role;

create function g19_private.notif01_duty_date(p_key text) returns date
language plpgsql immutable strict set search_path = '' as $$
begin
  if p_key !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then return null; end if;
  return p_key::date;
exception when datetime_field_overflow or invalid_datetime_format then
  return null;
end
$$;

create view g19_private.notif01_deadlines with (security_invoker = true) as
select n.id, n.device_id, n.category, n.read_at,
  case
    when n.category = 'announcements' and a.id is not null then
      case when a.expires_at is null then 'announcement_unlimited' else 'announcement_limited' end
    when n.category = 'duties' and job.missed then 'duty_missed'
    when n.category = 'duties' and (job.request_id is not null or duty.starts_on is not null) then 'duty_upcoming'
    else 'unclassified'
  end as reason,
  case
    when n.category = 'announcements' and a.id is not null then
      coalesce(a.expires_at, n.received_at + interval '720 hours')
    when n.category = 'duties' and job.missed then
      case when isfinite(n.received_at) then n.received_at + interval '168 hours' end
    when n.category = 'duties' and (job.request_id is not null or duty.starts_on is not null) then
      (coalesce(job.starts_on, duty.starts_on) + 5)::timestamp at time zone 'Europe/Warsaw'
  end as expires_at
from g19_private.notification_inbox n
join g19_private.devices d on d.id = n.device_id
left join g19_private.announcements a on n.category = 'announcements' and a.id = n.event_key
left join g19_private.manual_duty_recipients recipient on n.category = 'duties' and recipient.notification_id = n.id
left join g19_private.manual_duty_push job on job.request_id = recipient.request_id
left join lateral (select g19_private.notif01_duty_date(n.event_key) as starts_on) duty
  on n.category = 'duties' and n.target = '#calendar-title' and n.title = 'Twój dyżur sprzątania'
  and g19_private.valid_duty(d.room, duty.starts_on)
where n.category <> 'messages' or (
  n.private_message_id is null and not exists (
    select 1 from g19_private.messages m
    where m.id = case when pg_input_is_valid(n.event_key, 'bigint') then n.event_key::bigint end
  )
);

revoke all on function g19_private.notif01_duty_date(text) from public, anon, authenticated, service_role;
revoke all on g19_private.notif01_deadlines from public, anon, authenticated, service_role;

create function public.g19_notification_view_v3(p_token text, p_limit integer default 50) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  actor g19_private.devices := g19_private.lock_device(p_token);
  private_enabled boolean := coalesce((select enabled from g19_private.private_chat_settings where singleton), false);
  result jsonb;
begin
  if p_limit is not null and p_limit < 1 then
    raise sqlstate 'PT400' using message = 'notification_limit_invalid';
  end if;
  with ordinary as materialized (
    select n.*, ttl.expires_at
    from g19_private.notif01_deadlines ttl
    join g19_private.notification_inbox n on n.id = ttl.id
    where ttl.device_id = actor.id
      and (ttl.expires_at is null or ttl.expires_at > statement_timestamp())
      and (n.category <> 'announcements' or g19_private.announcement_is_active(n.event_key, false))
  ), unread_messages as (
    select 0 as peer, 'general' as thread, m.id as seq, m.body, m.created_at
    from g19_private.messages m
    join g19_private.devices author on author.id = m.device_id
    where (author.room, author.generation) <> (actor.room, actor.generation)
      -- Legacy browser and notification markers cannot prove a message was viewed.
      and m.id > coalesce((select last_id from g19_private.general_read_cursors
        where room = actor.room and generation = actor.generation), 0)
      and m.created_at >= (select min(created_at) from g19_private.devices
        where room = actor.room and generation = actor.generation)
    union all
    select case when c.room_low = actor.room then c.room_high else c.room_low end,
      c.id::text, m.seq, m.body, m.created_at
    from g19_private.private_current_period cp
    join g19_private.private_members member on member.room = cp.room and member.period_id = cp.period_id
    join g19_private.private_conversations c on c.id = member.conversation_id
    join g19_private.private_messages m on m.conversation_id = c.id and m.sender_room <> actor.room
    left join g19_private.private_read_cursors cursor on cursor.conversation_id = c.id
      and cursor.room = cp.room and cursor.period_id = cp.period_id
    where private_enabled and cp.room = actor.room and g19_private.private_readable(actor.id, c.id)
      and m.seq > coalesce(cursor.last_read_seq, 0)
  ), thread_counts as (
    select m.peer, m.thread, max(m.seq) as through_id, count(*) as volume,
      max(m.seq) > coalesce(ack.through_id, 0) as highlighted
    from unread_messages m
    left join g19_private.notification_group_ack ack on ack.device_id = actor.id and ack.thread = m.thread
    group by m.peer, m.thread, ack.through_id
  ), latest_messages as (
    select distinct on (thread) thread, body, created_at from unread_messages
    order by thread, created_at desc, seq desc
  ), threads as materialized (
    select counts.*, left(regexp_replace(latest.body, '[[:space:]]+', ' ', 'g'), 120) as preview,
      latest.created_at as latest
    from thread_counts counts join latest_messages latest using (thread)
  ), groups as (
    select distinct on (peer) peer, thread, preview, latest,
      sum(volume) over (partition by peer) as volume,
      bool_or(highlighted) over (partition by peer) as highlighted
    from threads order by peer, latest desc, thread
  ), items as (
    select n.id as position, n.created_at, jsonb_build_object(
      'id', n.id::text, 'category', n.category, 'title', n.title, 'description', n.description,
      'target', n.target, 'createdAt', n.created_at, 'expiresAt', n.expires_at, 'read', n.read_at is not null) as item
    from (select * from ordinary order by created_at desc, id desc limit coalesce(p_limit, 50)) n
    union all
    select -g.peer-1, g.latest, jsonb_build_object(
      'id', 'group:' || g.peer, 'category', 'messages', 'kind', 'group', 'count', g.volume,
      'title', case when g.peer = 0 then 'Dyskusje · Ogólne' else 'Pokój nr ' || g.peer end,
      'description', g.preview, 'createdAt', g.latest, 'read', not g.highlighted,
      'target', case when g.peer = 0 then '#dyskusje' else '#dyskusje/prywatne/' || g.thread end)
    from groups g
  )
  select jsonb_build_object(
    'items', coalesce((select jsonb_agg(item order by created_at desc, position desc) from items), '[]'::jsonb),
    'unread', (select count(*) from ordinary where read_at is null) + (select count(*) from groups where highlighted),
    'ordinaryCount', (select count(*) from ordinary),
    'announcementsUnread', (select count(*) from ordinary where category = 'announcements' and read_at is null),
    'chatUnread', coalesce((select sum(volume) from threads), 0),
    'ordinaryUnread', coalesce((select jsonb_agg(id::text) from ordinary where read_at is null), '[]'::jsonb),
    'groupsThrough', coalesce((select jsonb_object_agg(thread, through_id::text) from threads), '{}'::jsonb),
    'expirations', coalesce((select jsonb_agg(jsonb_build_object(
      'at', expiry.expires_at, 'category', expiry.category, 'unread', expiry.volume, 'total', expiry.total))
      from (select expires_at, category, count(*) filter (where read_at is null) as volume, count(*) as total
        from ordinary where expires_at is not null group by expires_at, category) expiry), '[]'::jsonb),
    'presenceItems', g19_private.inbox_snapshot(p_token, array['duties','messages','announcements'], private_enabled)->'items'
  ) into result;
  return result;
end
$$;

create function public.g19_notification_ack_v3(p_token text, p_ids bigint[], p_groups jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor g19_private.devices := g19_private.lock_device(p_token);
begin
  if p_groups is not null and jsonb_typeof(p_groups) <> 'object' then
    raise sqlstate 'PT400' using message = 'notification_groups_invalid';
  end if;
  if exists (
    select 1 from jsonb_each_text(p_groups) ack
    where ack.value is null or ack.value !~ '^[1-9][0-9]{0,18}$'
      or not pg_input_is_valid(ack.value, 'bigint')
  ) then
    raise sqlstate 'PT400' using message = 'invalid_message_cursor';
  end if;
  update g19_private.notification_inbox set read_at = statement_timestamp()
    where device_id = actor.id and read_at is null and id = any(p_ids)
      and id in (select deadline.id from g19_private.notif01_deadlines deadline where deadline.device_id = actor.id);
  insert into g19_private.notification_group_ack(device_id, thread, through_id)
  select actor.id, ack.key, ack.value::bigint
  from jsonb_each_text(p_groups) ack
  where case
    when ack.key = 'general' then exists(select 1 from g19_private.messages where id = ack.value::bigint)
    when ack.key ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
      g19_private.private_readable(actor.id, ack.key::uuid)
      and exists(select 1 from g19_private.private_messages where conversation_id = ack.key::uuid and seq = ack.value::bigint)
    else false
  end
  on conflict (device_id, thread) do update
    set through_id = greatest(notification_group_ack.through_id, excluded.through_id);
end
$$;

create function public.g19_general_seen_v3(p_token text, p_seen bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor g19_private.devices := g19_private.lock_device(p_token);
begin
  if not exists(select 1 from g19_private.messages where id = p_seen) then
    raise sqlstate 'PT400' using message = 'invalid_message_cursor';
  end if;
  insert into g19_private.general_read_cursors(room, generation, last_id)
    values (actor.room, actor.generation, p_seen)
    on conflict (room, generation) do update set last_id = greatest(general_read_cursors.last_id, excluded.last_id);
  -- Preserve the existing per-device delivery acknowledgement on actual viewing.
  update g19_private.notification_inbox n set read_at = statement_timestamp()
    where n.device_id = actor.id and n.category = 'messages' and n.private_message_id is null and n.read_at is null
      and case when pg_input_is_valid(n.event_key, 'bigint') then n.event_key::bigint end <= p_seen;
end
$$;

create function public.g19_private_seen_v3(p_token text, p_conversation uuid, p_seen bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform g19_private.require_private_enabled();
  perform g19_private.require_private_conversation(p_token, p_conversation);
  perform g19_private.mark_private_read(g19_private.lock_device(p_token), p_conversation, p_seen);
end
$$;

revoke all on function public.g19_notification_view_v3(text, integer), public.g19_notification_ack_v3(text, bigint[], jsonb),
  public.g19_general_seen_v3(text, bigint), public.g19_private_seen_v3(text, uuid, bigint)
  from public, anon, authenticated, service_role;
grant execute on function public.g19_notification_view_v3(text, integer), public.g19_notification_ack_v3(text, bigint[], jsonb),
  public.g19_general_seen_v3(text, bigint), public.g19_private_seen_v3(text, uuid, bigint) to anon;

create or replace function public.g19_chat_capabilities() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('version', 1, 'replies', true, 'notificationInboxV3', true,
    'privateChat', coalesce((select enabled from g19_private.private_chat_settings where singleton), false));
$$;

-- Keep the legacy single-item contract. Bulk notification acknowledgement is
-- not evidence that a private dialog was viewed.
create or replace function public.g19_notification_read_v2(p_token text, p_id bigint, p_categories text[])
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor g19_private.devices;
  selected record;
begin
  perform public.g19_notification_read(p_token, p_id, p_categories);
  if p_id is null or not coalesce('messages' = any(p_categories), false) then return; end if;
  if not exists(select 1 from g19_private.private_chat_settings where singleton and enabled) then return; end if;
  actor := g19_private.lock_device(p_token);
  for selected in
    select n.private_conversation_id as conversation, m.seq as seen
    from g19_private.notification_inbox n
    join g19_private.private_messages m on m.id = n.private_message_id
    where n.id = p_id and n.device_id = actor.id
      and g19_private.private_readable(actor.id, n.private_conversation_id)
  loop
    perform g19_private.mark_private_read(actor, selected.conversation, selected.seen);
  end loop;
end
$$;
