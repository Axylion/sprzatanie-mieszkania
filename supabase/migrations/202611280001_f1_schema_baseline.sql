-- Goleszan 19 application schema only. Apply to a new database in a transaction.
-- Provision Supabase Auth and environment dependencies separately.
--
-- PostgreSQL database dump
--


-- Dumped from database version 17.12 (Ubuntu 17.12-1.pgdg24.04+1)
-- Dumped by pg_dump version 17.12 (Ubuntu 17.12-1.pgdg24.04+1)

SET LOCAL client_encoding = 'UTF8';
SET LOCAL standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', true);
SET LOCAL check_function_bodies = false;
SET LOCAL xmloption = content;
SET LOCAL client_min_messages = warning;
SET LOCAL row_security = off;

--
-- Name: g19_private; Type: SCHEMA; Schema: -; Owner: postgres
--

CREATE ROLE g19_room_admin NOLOGIN;
CREATE SCHEMA g19_private;


ALTER SCHEMA g19_private OWNER TO postgres;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: pg_database_owner
--




--
-- Name: active_devices(smallint, integer); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.active_devices(p_room smallint, p_generation integer) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select count(*) from g19_private.devices
  where room = p_room and generation = p_generation and revoked_at is null;
$$;


ALTER FUNCTION g19_private.active_devices(p_room smallint, p_generation integer) OWNER TO postgres;

--
-- Name: announcement_default_expiry(timestamp with time zone); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.announcement_default_expiry(p_published_at timestamp with time zone) RETURNS timestamp with time zone
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select (((p_published_at at time zone 'Europe/Warsaw')::date + 31)::timestamp) at time zone 'Europe/Warsaw';
$$;


ALTER FUNCTION g19_private.announcement_default_expiry(p_published_at timestamp with time zone) OWNER TO postgres;

--
-- Name: announcement_is_active(text, boolean); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.announcement_is_active(p_id text, p_for_push boolean) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select exists (
    select 1 from g19_private.announcements a
    where a.id = p_id and a.state = 'published'
      and (not p_for_push or a.push_title is not null) and a.published_at <= statement_timestamp()
      and (a.expires_at is null or a.expires_at > statement_timestamp())
  );
$$;


ALTER FUNCTION g19_private.announcement_is_active(p_id text, p_for_push boolean) OWNER TO postgres;

--
-- Name: announcement_plain_text(jsonb); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.announcement_plain_text(p_nodes jsonb) RETURNS text
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  select coalesce(string_agg(
    case when jsonb_typeof(item) = 'string' then item #>> '{}'
      when item->>'tag' = 'br' then E'\n'
      when item->>'tag' in ('p','h2','h3','li','ul','ol')
        then g19_private.announcement_plain_text(item->'children') || E'\n'
      else g19_private.announcement_plain_text(item->'children')
    end, '' order by ordinal), '')
  from jsonb_array_elements(p_nodes) with ordinality as nodes(item, ordinal);
$$;


ALTER FUNCTION g19_private.announcement_plain_text(p_nodes jsonb) OWNER TO postgres;

--
-- Name: classify_browser(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.classify_browser() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  if new.browser_hash is not null then
    -- Serialize registrations of the same identifier, including across rooms.
    perform pg_advisory_xact_lock(hashtextextended(encode(new.browser_hash, 'hex'), 19));
    select exists(select 1 from g19_private.devices where browser_hash = new.browser_hash)
      into new.browser_known;
  end if;
  return new;
end;
$$;


ALTER FUNCTION g19_private.classify_browser() OWNER TO postgres;

--
-- Name: clean_message(text); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.clean_message(p_body text) RETURNS text
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO ''
    AS $$
declare clean text;
begin
 if p_body is null or char_length(p_body)>1500 then raise sqlstate 'PT400' using message='message_invalid'; end if;
 clean:=btrim(p_body,U&'\0009\000a\000b\000c\000d\0020\00a0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200a\2028\2029\202f\205f\3000\feff');
 if clean='' then raise sqlstate 'PT400' using message='message_invalid'; end if;
 return clean;
end $$;


ALTER FUNCTION g19_private.clean_message(p_body text) OWNER TO postgres;

--
-- Name: drop_private_presence_revoked(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.drop_private_presence_revoked() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin delete from g19_private.private_presence where device_id=new.id;return new;end $$;


ALTER FUNCTION g19_private.drop_private_presence_revoked() OWNER TO postgres;

--
-- Name: drop_revoked_subscription(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.drop_revoked_subscription() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  delete from g19_private.push_subscriptions where device_id = new.id;
  return new;
end;
$$;


ALTER FUNCTION g19_private.drop_revoked_subscription() OWNER TO postgres;

--
-- Name: duty_reminder(timestamp with time zone); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.duty_reminder(p_now timestamp with time zone) RETURNS TABLE(duty_room integer, saturday date, due_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  with local_clock as (select p_now at time zone 'Europe/Warsaw' as local_time)
  select ((((local_time::date + 1 - date '2026-10-31') / 7 + 2) % 4 + 4) % 4 + 1),
    local_time::date + 1, (local_time::date + time '14:00') at time zone 'Europe/Warsaw'
  from local_clock where extract(isodow from local_time) = 5 and local_time::time >= time '14:00';
$$;


ALTER FUNCTION g19_private.duty_reminder(p_now timestamp with time zone) OWNER TO postgres;

--
-- Name: inbox_snapshot(text, text[], boolean); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.inbox_snapshot(p_token text, p_categories text[], p_private boolean) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare actor g19_private.devices:=g19_private.lock_device(p_token); result jsonb; unread bigint;
begin
 with eligible as materialized(select n.* from g19_private.notification_inbox n where n.device_id=actor.id and n.category=any(p_categories)
  and(n.category<>'announcements' or g19_private.announcement_is_active(n.event_key,false))
  and(n.private_conversation_id is null or(p_private and g19_private.private_readable(actor.id,n.private_conversation_id))))
 select (select count(*) from eligible where read_at is null),
  (select coalesce(jsonb_agg(jsonb_build_object('id',n.id::text,'title',n.title,'description',n.description,'target',n.target,'category',n.category,
   'kind',case when n.private_conversation_id is not null then 'private' else 'general' end,'conversation',n.private_conversation_id,
   'createdAt',n.created_at,'receivedAt',n.received_at,'read',n.read_at is not null) order by n.created_at desc,n.id desc),'[]'::jsonb)
   from(select * from eligible order by created_at desc,id desc limit 50)n)
 into unread,result;
 return jsonb_build_object('items',result,'unread',unread);
end $$;


ALTER FUNCTION g19_private.inbox_snapshot(p_token text, p_categories text[], p_private boolean) OWNER TO postgres;

SET LOCAL default_tablespace = '';

SET LOCAL default_table_access_method = heap;

--
-- Name: devices; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.devices (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    room smallint NOT NULL,
    generation integer NOT NULL,
    token_hash bytea NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    revoked_at timestamp with time zone,
    next_message_at timestamp with time zone,
    next_reaction_at timestamp with time zone,
    enrollment_hash bytea,
    enrollment_nonce uuid,
    device_kind text,
    browser_hash bytea,
    revoke_reason text,
    browser_known boolean,
    CONSTRAINT devices_device_kind_check CHECK ((device_kind = ANY (ARRAY['phone'::text, 'computer'::text, 'other'::text]))),
    CONSTRAINT devices_revoke_reason_check CHECK ((revoke_reason = ANY (ARRAY['resident'::text, 'admin'::text])))
);


ALTER TABLE g19_private.devices OWNER TO postgres;

--
-- Name: lock_device(text); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.lock_device(p_token text) RETURNS g19_private.devices
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare device g19_private.devices; current_generation integer;
begin
 select * into device from g19_private.devices where token_hash=g19_private.token_hash(p_token);
 if not found then raise sqlstate 'PT401' using message='device_invalid'; end if;
 select generation into current_generation from g19_private.rooms where room=device.room for share;
 select * into device from g19_private.devices where id=device.id for no key update;
 if device.revoked_at is not null or device.generation<>current_generation then
  raise sqlstate 'PT401' using message='device_invalid';
 end if;
 return device;
end $$;


ALTER FUNCTION g19_private.lock_device(p_token text) OWNER TO postgres;

--
-- Name: lock_device_room(text); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.lock_device_room(p_token text) RETURNS g19_private.devices
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare
  device_room smallint;
begin
  select room into device_room from g19_private.devices
    where token_hash = g19_private.token_hash(p_token);
  if not found then raise sqlstate 'PT401' using message = 'device_invalid'; end if;
  perform 1 from g19_private.rooms where room = device_room for update;
  return g19_private.lock_device(p_token);
end;
$$;


ALTER FUNCTION g19_private.lock_device_room(p_token text) OWNER TO postgres;

--
-- Name: manual_duty_result(uuid); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.manual_duty_result(p_request_id uuid) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  with result as (
    select (select created_at from g19_private.manual_duty_push where request_id = p_request_id) as created_at,
      count(*) as total, count(*) filter (where outcome = 'sent') as sent,
      count(*) filter (where outcome is not null) as finished
    from g19_private.manual_duty_recipients where request_id = p_request_id
  )
  select jsonb_build_object('requestId', p_request_id, 'total', total, 'sent', sent,
    'expiresAt', created_at + interval '4 minutes',
    'status', case when total = 0 then 'none' when total = sent then 'sent'
      when finished < total and created_at >= now() - interval '4 minutes' then 'pending'
      when sent > 0 then 'partial' else 'failed' end)
  from result where created_at is not null;
$$;


ALTER FUNCTION g19_private.manual_duty_result(p_request_id uuid) OWNER TO postgres;

--
-- Name: mark_private_read(g19_private.devices, uuid, bigint); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.mark_private_read(p_actor g19_private.devices, p_conversation uuid, p_seen bigint) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare own_period uuid;
begin
 if p_seen is null then return; end if;
 if not exists(select 1 from g19_private.private_messages where conversation_id=p_conversation and seq=p_seen) then raise sqlstate 'PT400' using message='invalid_message_cursor'; end if;
 select period_id into own_period from g19_private.private_current_period where room=p_actor.room;
 insert into g19_private.private_read_cursors(conversation_id,room,period_id,last_read_seq,read_at)
 values(p_conversation,p_actor.room,own_period,p_seen,statement_timestamp())
 on conflict(conversation_id,room,period_id) do update set last_read_seq=greatest(private_read_cursors.last_read_seq,excluded.last_read_seq),read_at=excluded.read_at;
 update g19_private.notification_inbox n set read_at=statement_timestamp()
 from g19_private.devices d,g19_private.private_messages m
 where n.device_id=d.id and d.room=p_actor.room and d.generation=p_actor.generation
 and n.private_conversation_id=p_conversation and n.private_message_id=m.id and m.seq<=p_seen and n.read_at is null;
end $$;


ALTER FUNCTION g19_private.mark_private_read(p_actor g19_private.devices, p_conversation uuid, p_seen bigint) OWNER TO postgres;

--
-- Name: notification_enabled(smallint, integer, text); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.notification_enabled(p_room smallint, p_generation integer, p_category text) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$ select true $$;


ALTER FUNCTION g19_private.notification_enabled(p_room smallint, p_generation integer, p_category text) OWNER TO postgres;

--
-- Name: notify_message(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.notify_message() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  insert into g19_private.notification_inbox (device_id, category, event_key, title, description, target, created_at)
  select d.id, 'messages', new.id::text, 'Nowa wiadomość',
    'Pokój nr ' || author.room || ' · Dyskusje', '#dyskusje', new.created_at
  from g19_private.devices author
  join g19_private.devices d on (d.room, d.generation) <> (author.room, author.generation)
  join g19_private.rooms r on r.room = d.room and r.generation = d.generation
  where author.id = new.device_id and d.revoked_at is null
    and g19_private.notification_enabled(d.room, d.generation, 'messages')
  on conflict (device_id, category, event_key) do nothing;
  return new;
end;
$$;


ALTER FUNCTION g19_private.notify_message() OWNER TO postgres;

--
-- Name: notify_private_message(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.notify_private_message() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
 insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at,private_conversation_id,private_message_id)
 select d.id,'messages','private:'||new.id::text,'Nowa wiadomość prywatna','Pokój nr '||new.sender_room,
 '#dyskusje/prywatne/'||new.conversation_id::text,new.created_at,new.conversation_id,new.id
 from g19_private.private_members member
 join g19_private.private_current_period cp on(cp.room,cp.period_id)=(member.room,member.period_id)
 join g19_private.rooms r on r.room=member.room and r.occupied
 join g19_private.devices d on d.room=r.room and d.generation=r.generation and d.revoked_at is null
 where member.conversation_id=new.conversation_id and member.room<>new.sender_room
 on conflict(device_id,category,event_key) do nothing;
 return new;
end $$;


ALTER FUNCTION g19_private.notify_private_message() OWNER TO postgres;

--
-- Name: private_readable(uuid, uuid); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.private_readable(p_device uuid, p_conversation uuid) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
 select exists(select 1 from g19_private.devices d join g19_private.rooms r on r.room=d.room and r.generation=d.generation and r.occupied
 join g19_private.private_current_period cp on cp.room=d.room
 join g19_private.private_members member on member.room=d.room and member.period_id=cp.period_id
 join g19_private.private_periods period on period.id=cp.period_id and period.ended_at is null
 where d.id=p_device and d.revoked_at is null and member.conversation_id=p_conversation);
$$;


ALTER FUNCTION g19_private.private_readable(p_device uuid, p_conversation uuid) OWNER TO postgres;

--
-- Name: private_unread(smallint, uuid, uuid); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.private_unread(p_room smallint, p_period uuid, p_conversation uuid) RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
 select count(*) from g19_private.private_messages m where m.conversation_id=p_conversation and m.sender_room<>p_room
 and m.seq>coalesce((select last_read_seq from g19_private.private_read_cursors where conversation_id=p_conversation and room=p_room and period_id=p_period),0);
$$;


ALTER FUNCTION g19_private.private_unread(p_room smallint, p_period uuid, p_conversation uuid) OWNER TO postgres;

--
-- Name: private_writable(uuid); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.private_writable(p_conversation uuid) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
 select exists(select 1 from g19_private.private_conversations c
 join g19_private.private_current_period l on (l.room,l.period_id)=(c.room_low,c.period_low)
 join g19_private.private_current_period h on (h.room,h.period_id)=(c.room_high,c.period_high)
 join g19_private.rooms lr on lr.room=l.room and lr.occupied
 join g19_private.rooms hr on hr.room=h.room and hr.occupied
 where c.id=p_conversation);
$$;


ALTER FUNCTION g19_private.private_writable(p_conversation uuid) OWNER TO postgres;

--
-- Name: record_blocked_attempt(smallint, integer, bytea); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.record_blocked_attempt(p_room smallint, p_generation integer, p_hash bytea) RETURNS void
    LANGUAGE sql
    SET search_path TO ''
    AS $$
  insert into g19_private.blocked_attempts(room, generation, device_id)
  select p_room, p_generation, device.id
  from (select 1) event
  left join lateral (select id from g19_private.devices where room = p_room and browser_hash = p_hash
    order by created_at desc, id desc limit 1) device on true;
$$;


ALTER FUNCTION g19_private.record_blocked_attempt(p_room smallint, p_generation integer, p_hash bytea) OWNER TO postgres;

--
-- Name: release_empty_room(smallint, integer); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.release_empty_room(p_room smallint, p_generation integer) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  if g19_private.active_devices(p_room, p_generation) = 0 then
    update g19_private.pairings set state = 'cancelled'
      where room = p_room and generation = p_generation and state in ('pending', 'approved');
    update g19_private.rooms set occupied = false where room = p_room;
  end if;
end;
$$;


ALTER FUNCTION g19_private.release_empty_room(p_room smallint, p_generation integer) OWNER TO postgres;

--
-- Name: private_conversations; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_conversations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    room_low smallint NOT NULL,
    period_low uuid NOT NULL,
    room_high smallint NOT NULL,
    period_high uuid NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    revision bigint DEFAULT 0 NOT NULL,
    CONSTRAINT private_conversations_check CHECK ((room_low < room_high)),
    CONSTRAINT private_conversations_revision_check CHECK ((revision >= 0))
);


ALTER TABLE g19_private.private_conversations OWNER TO postgres;

--
-- Name: require_private_conversation(text, uuid); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.require_private_conversation(p_token text, p_conversation uuid) RETURNS g19_private.private_conversations
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare
  viewer_room smallint;
  viewer g19_private.devices;
  conversation g19_private.private_conversations;
begin
  select room into viewer_room from g19_private.devices
    where token_hash = g19_private.token_hash(p_token);
  if not found then raise sqlstate 'PT401' using message = 'device_invalid'; end if;
  select * into conversation from g19_private.private_conversations where id = p_conversation;
  if not found or viewer_room not in (conversation.room_low, conversation.room_high) then
    raise sqlstate 'PT404' using message = 'private_conversation_unavailable';
  end if;
  -- Always acquire both room locks in numeric order before the device lock.
  perform 1 from g19_private.rooms where room in (conversation.room_low, conversation.room_high)
    order by room for share;
  viewer := g19_private.lock_device(p_token);
  if not exists (
    select 1 from g19_private.private_current_period current_period
      join g19_private.private_periods period on period.id = current_period.period_id and period.ended_at is null
      join g19_private.rooms room on room.room = current_period.room and room.occupied
    where current_period.room = viewer.room and current_period.period_id =
      case when viewer.room = conversation.room_low then conversation.period_low else conversation.period_high end
  ) then raise sqlstate 'PT404' using message = 'private_conversation_unavailable'; end if;
  return conversation;
end;
$$;


ALTER FUNCTION g19_private.require_private_conversation(p_token text, p_conversation uuid) OWNER TO postgres;

--
-- Name: require_private_enabled(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.require_private_enabled() RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  if not exists(select 1 from g19_private.private_chat_settings where singleton and enabled) then
    raise sqlstate 'PT503' using message='private_chat_unavailable';
  end if;
end $$;


ALTER FUNCTION g19_private.require_private_enabled() OWNER TO postgres;

--
-- Name: require_web_admin(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.require_web_admin() RETURNS uuid
    LANGUAGE plpgsql STABLE
    SET search_path TO ''
    AS $$
declare
  actor uuid := auth.uid();
begin
  if not exists (
    select 1 from g19_private.web_admin admin join auth.sessions s on s.user_id = admin.user_id
    where admin.user_id = actor and s.id::text = auth.jwt()->>'session_id'
      and s.created_at > statement_timestamp() - interval '1 hour'
  ) then
    raise sqlstate 'PT403' using message = 'admin_required';
  end if;
  return actor;
end;
$$;


ALTER FUNCTION g19_private.require_web_admin() OWNER TO postgres;

--
-- Name: require_writable_private_conversation(text, uuid); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.require_writable_private_conversation(p_token text, p_conversation uuid) RETURNS g19_private.private_conversations
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare conversation g19_private.private_conversations := g19_private.require_private_conversation(p_token, p_conversation);
begin
  if not exists (
    select 1 from g19_private.private_current_period l
      join g19_private.rooms lr on lr.room = l.room and lr.occupied
      join g19_private.private_current_period h on h.room = conversation.room_high
      join g19_private.rooms hr on hr.room = h.room and hr.occupied
    where l.room = conversation.room_low and l.period_id = conversation.period_low
      and h.period_id = conversation.period_high
  ) then raise sqlstate 'PT409' using message = 'private_conversation_archived'; end if;
  return conversation;
end;
$$;


ALTER FUNCTION g19_private.require_writable_private_conversation(p_token text, p_conversation uuid) OWNER TO postgres;

--
-- Name: rotate_private_period(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.rotate_private_period() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare old_period uuid; new_period uuid;
begin
  if (old.occupied and not new.occupied) or old.generation is distinct from new.generation then
    select period_id into strict old_period from g19_private.private_current_period
      where room = new.room for update;
    update g19_private.private_periods set ended_at = clock_timestamp()
      where id = old_period and ended_at is null;
    insert into g19_private.private_periods (room) values (new.room) returning id into new_period;
    update g19_private.private_current_period set period_id = new_period where room = new.room;
  end if;
  return new;
end;
$$;


ALTER FUNCTION g19_private.rotate_private_period() OWNER TO postgres;

--
-- Name: seed_private_members(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.seed_private_members() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  insert into g19_private.private_members (conversation_id, room, period_id)
    values (new.id, new.room_low, new.period_low), (new.id, new.room_high, new.period_high);
  return new;
end;
$$;


ALTER FUNCTION g19_private.seed_private_members() OWNER TO postgres;

--
-- Name: token_hash(text); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.token_hash(p_token text) RETURNS bytea
    LANGUAGE sql IMMUTABLE STRICT
    SET search_path TO ''
    AS $_$
  select case when p_token ~ '^[0-9a-f]{64}$'
    then pg_catalog.sha256(pg_catalog.convert_to(p_token, 'UTF8')) end;
$_$;


ALTER FUNCTION g19_private.token_hash(p_token text) OWNER TO postgres;

--
-- Name: valid_duty(integer, date); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.valid_duty(p_room integer, p_starts_on date) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    SET search_path TO ''
    AS $$
  select coalesce(case when isfinite(p_starts_on) then
    extract(isodow from p_starts_on) = 6
    and mod(mod((p_starts_on - date '2026-10-31') / 7 + 2, 4) + 4, 4) + 1 = p_room
    else false end, false);
$$;


ALTER FUNCTION g19_private.valid_duty(p_room integer, p_starts_on date) OWNER TO postgres;

--
-- Name: validate_announcement_nodes(jsonb, integer); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.validate_announcement_nodes(p_nodes jsonb, p_depth integer DEFAULT 0) RETURNS void
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO ''
    AS $_$
declare
  item jsonb;
  tag text;
begin
  if jsonb_typeof(p_nodes) is distinct from 'array' or p_depth > 12 then
    raise sqlstate 'PT400' using message = 'invalid_announcement_content';
  end if;
  for item in select value from jsonb_array_elements(p_nodes) loop
    if jsonb_typeof(item) = 'string' then continue; end if;
    if jsonb_typeof(item) is distinct from 'object' then
      raise sqlstate 'PT400' using message = 'invalid_announcement_content';
    end if;
    tag := item->>'tag';
    if tag is null or tag not in ('p','h2','h3','strong','em','u','ul','ol','li','br','a')
      or exists (select 1 from jsonb_object_keys(item) as k(key)
                 where k.key not in ('tag','children') and (tag <> 'a' or k.key <> 'href'))
      or (tag = 'a' and (jsonb_typeof(item->'href') is distinct from 'string'
        or length(item->>'href') > 2048
        or item->>'href' !~* '^https?://[^/?#[:space:][:cntrl:]]+([/?#][^[:space:][:cntrl:]]*)?$'
        or position(chr(92) in item->>'href') > 0))
      or (tag = 'br' and item->'children' is distinct from '[]'::jsonb) then
      raise sqlstate 'PT400' using message = 'invalid_announcement_content';
    end if;
    perform g19_private.validate_announcement_nodes(item->'children', p_depth + 1);
  end loop;
end;
$_$;


ALTER FUNCTION g19_private.validate_announcement_nodes(p_nodes jsonb, p_depth integer) OWNER TO postgres;

--
-- Name: validate_private_message(); Type: FUNCTION; Schema: g19_private; Owner: postgres
--

CREATE FUNCTION g19_private.validate_private_message() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
 if not g19_private.private_writable(new.conversation_id) then raise sqlstate 'PT409' using message='private_conversation_archived'; end if;
 if not exists(select 1 from g19_private.devices d join g19_private.rooms r on r.room=d.room and r.generation=d.generation
 join g19_private.private_current_period cp on cp.room=d.room and cp.period_id=new.sender_period
 where d.id=new.device_id and d.room=new.sender_room and d.revoked_at is null) then raise sqlstate 'PT401' using message='device_invalid'; end if;
 if new.reply_to is not null and not exists(select 1 from g19_private.private_messages where conversation_id=new.conversation_id and id=new.reply_to and seq<new.seq) then
 raise sqlstate 'PT404' using message='reply_unavailable'; end if;
 return new;
end $$;


ALTER FUNCTION g19_private.validate_private_message() OWNER TO postgres;

--
-- Name: g19_admin_change_resident(integer, integer, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_admin_change_resident(p_room integer, p_generation integer, p_active_devices integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  current_generation integer;
  active integer;
begin
  select generation into current_generation from g19_private.rooms where room = p_room for update;
  if not found then
    raise log 'G19 room reset rejected (room_invalid) by % for room %', session_user, p_room;
    raise sqlstate 'PT400' using message = 'room_invalid';
  end if;
  select count(*) into active from g19_private.devices
    where room = p_room and generation = current_generation and revoked_at is null;
  if current_generation is distinct from p_generation or active is distinct from p_active_devices then
    raise log 'G19 room reset rejected (room_changed) by % for room %', session_user, p_room;
    raise sqlstate 'PT409' using message = 'room_changed';
  end if;

  insert into g19_private.blocked_browsers (room, browser_hash)
    select room, browser_hash from g19_private.devices
    where room = p_room and generation = current_generation and browser_hash is not null
    on conflict do nothing;
  update g19_private.devices set revoked_at = clock_timestamp(), revoke_reason = 'admin'
    where room = p_room and generation = current_generation and revoked_at is null;
  delete from g19_private.notification_presence p using g19_private.devices d
    where p.device_id = d.id and d.room = p_room and d.generation = current_generation;
  update g19_private.pairings set state = 'cancelled'
    where room = p_room and generation = current_generation and state in ('pending','approved');
  update g19_private.rooms set generation = generation + 1, occupied = false where room = p_room;
  update g19_private.chat_revision set version = version + 1 where singleton = true;
  insert into g19_private.room_reset_audit (room, generation, result, devices_revoked)
    values (p_room, current_generation, 'revoked', active);
  return active;
end;
$$;


ALTER FUNCTION public.g19_admin_change_resident(p_room integer, p_generation integer, p_active_devices integer) OWNER TO postgres;

--
-- Name: g19_admin_rooms(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_admin_rooms() RETURNS TABLE(room smallint, generation integer, active_devices bigint, occupied boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select r.room, r.generation, count(d.id), r.occupied
  from g19_private.rooms r left join g19_private.devices d
    on d.room = r.room and d.generation = r.generation and d.revoked_at is null
  group by r.room, r.generation, r.occupied order by r.room;
$$;


ALTER FUNCTION public.g19_admin_rooms() OWNER TO postgres;

--
-- Name: g19_announcement_delivery_active(bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_announcement_delivery_active(p_id bigint) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select exists (
    select 1 from g19_private.notification_inbox n
    where n.id = p_id and n.category = 'announcements'
      and g19_private.announcement_is_active(n.event_key, true)
  );
$$;


ALTER FUNCTION public.g19_announcement_delivery_active(p_id bigint) OWNER TO postgres;

--
-- Name: g19_bind(integer, text, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_bind(p_room integer, p_proof text, p_browser text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  target g19_private.rooms;
  device g19_private.devices;
  proof_hash bytea := g19_private.token_hash(p_proof);
  nonce uuid;
  token text;
begin
  if proof_hash is null then raise sqlstate 'PT400' using message = 'proof_invalid'; end if;
  select * into target from g19_private.rooms where room = p_room for update;
  if not found then raise sqlstate 'PT400' using message = 'room_invalid'; end if;

  if p_browser is not null and g19_private.token_hash(p_browser) is null then
    raise sqlstate 'PT400' using message = 'browser_invalid';
  end if;
  if exists (select 1 from g19_private.blocked_browsers
      where room = p_room and browser_hash = g19_private.token_hash(p_browser)) then
    perform g19_private.record_blocked_attempt(target.room, target.generation, g19_private.token_hash(p_browser));
    perform set_config('response.status', '403', true);
    return jsonb_build_object('message', 'browser_blocked');
  end if;

  select * into device from g19_private.devices where enrollment_hash = proof_hash;
  if found then
    if device.room <> p_room or device.revoked_at is not null or device.generation <> target.generation
       or (device.browser_hash is not null and p_browser is not null
         and device.browser_hash <> g19_private.token_hash(p_browser)) then
      raise sqlstate 'PT401' using message = 'device_invalid';
    end if;
    if device.browser_hash is null and p_browser is not null then
      update g19_private.devices set browser_hash = g19_private.token_hash(p_browser) where id = device.id;
    end if;
    token := encode(sha256(convert_to(p_proof || device.enrollment_nonce::text, 'UTF8')), 'hex');
    return jsonb_build_object('token', token, 'room', p_room);
  end if;
  if target.occupied then raise sqlstate 'PT409' using message = 'room_occupied'; end if;

  nonce := gen_random_uuid();
  token := encode(sha256(convert_to(p_proof || nonce::text, 'UTF8')), 'hex');
  insert into g19_private.devices (room, generation, token_hash, enrollment_hash, enrollment_nonce, browser_hash)
    values (p_room, target.generation, g19_private.token_hash(token), proof_hash, nonce, g19_private.token_hash(p_browser));
  update g19_private.rooms set occupied = true where room = p_room;
  return jsonb_build_object('token', token, 'room', p_room);
end;
$$;


ALTER FUNCTION public.g19_bind(p_room integer, p_proof text, p_browser text) OWNER TO postgres;

--
-- Name: g19_chat_capabilities(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_chat_capabilities() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
 select jsonb_build_object('version',1,'replies',true,'privateChat',coalesce((select enabled from g19_private.private_chat_settings where singleton),false));
$$;


ALTER FUNCTION public.g19_chat_capabilities() OWNER TO postgres;

--
-- Name: g19_chat_navigation_count(text, bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_chat_navigation_count(p_token text, p_seen bigint) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  device g19_private.devices := g19_private.lock_device(p_token);
  newest bigint;
  unread bigint;
begin
  select coalesce(max(id), 0) into newest from g19_private.messages;
  if p_seen is not null and p_seen < 0 then
    raise sqlstate 'PT400' using message = 'invalid_message_cursor';
  end if;
  select count(*) into unread from g19_private.messages m
    join g19_private.devices author on author.id = m.device_id
    where m.id > coalesce(p_seen, newest) and m.id <= newest
      and (author.room, author.generation) <> (device.room, device.generation);
  return jsonb_build_object('latest', newest::text, 'unread', unread);
end;
$$;


ALTER FUNCTION public.g19_chat_navigation_count(p_token text, p_seen bigint) OWNER TO postgres;

--
-- Name: g19_db_notification_tick(boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_db_notification_tick(p_duty_enabled boolean) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select public.g19_notification_tick(coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', a.id, 'title', a.push_title, 'summary', a.push_body,
      'published', a.published_at, 'expires', a.expires_at
    ))
    from g19_private.announcements a
    where a.state = 'published' and a.push_title is not null
      and a.published_at <= statement_timestamp()
      and (a.expires_at is null or a.expires_at > statement_timestamp())
  ), '[]'::jsonb), p_duty_enabled);
$$;


ALTER FUNCTION public.g19_db_notification_tick(p_duty_enabled boolean) OWNER TO postgres;

--
-- Name: g19_general_message(text, bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_general_message(p_token text, p_message bigint) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices:=g19_private.lock_device(p_token); endpoint bigint;
begin
 if not exists(select 1 from g19_private.messages where id=p_message) then raise sqlstate 'PT404' using message='reply_unavailable'; end if;
 select coalesce(max(id),p_message) into endpoint from (select id from g19_private.messages where id>=p_message order by id limit 20) entries;
 return public.g19_read(p_token,endpoint+1,null) || jsonb_build_object('focusId',p_message::text,'before',(endpoint+1)::text);
end $$;


ALTER FUNCTION public.g19_general_message(p_token text, p_message bigint) OWNER TO postgres;

--
-- Name: g19_legacy_read(text, bigint, bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_legacy_read(p_token text, p_before bigint DEFAULT NULL::bigint, p_version bigint DEFAULT NULL::bigint) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  viewer g19_private.devices;
  revision bigint;
  result jsonb;
begin
  select d.* into viewer from g19_private.devices d join g19_private.rooms r using (room)
    where d.token_hash = g19_private.token_hash(p_token)
      and d.revoked_at is null and d.generation = r.generation;
  if not found then raise sqlstate 'PT401' using message = 'device_invalid'; end if;

  select version into revision from g19_private.chat_revision;
  if p_version = revision then
    return jsonb_build_object('version', revision, 'unchanged', true, 'deviceCount', g19_private.active_devices(viewer.room, viewer.generation));
  end if;

  with page as materialized (
    select m.* from g19_private.messages m
    where p_before is null or m.id < p_before
    order by m.id desc limit 41
  ), entries as (
    select p.id, jsonb_build_object(
      'id', p.id::text, 'body', p.body, 'createdAt', p.created_at,
      'room', d.room, 'former', d.generation <> r.generation, 'mine', d.room = viewer.room and d.generation = viewer.generation,
      'up', votes.up, 'down', votes.down, 'vote', votes.mine
    ) as entry
    from (select * from page order by id desc limit 40) p
    join g19_private.devices d on d.id = p.device_id
    join g19_private.rooms r on r.room = d.room
    cross join lateral (
      select count(*) filter (where vote = 1) as up, count(*) filter (where vote = -1) as down,
        coalesce(max(vote) filter (where room = viewer.room and generation = viewer.generation), 0) as mine
      from g19_private.reactions where message_id = p.id
    ) votes
  )
  select jsonb_build_object(
    'version', revision,
    'room', viewer.room,
    'deviceCount', g19_private.active_devices(viewer.room, viewer.generation),
    'hasOlder', (select count(*) > 40 from page),
    'messages', coalesce(jsonb_agg(entry order by id), '[]'::jsonb)
  ) into result from entries;
  return result;
end;
$$;


ALTER FUNCTION public.g19_legacy_read(p_token text, p_before bigint, p_version bigint) OWNER TO postgres;

--
-- Name: g19_legacy_send(text, uuid, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_legacy_send(p_token text, p_request uuid, p_body text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  device g19_private.devices;
  existing g19_private.messages;
  clean_body text;
  message_id bigint;
begin
  device := g19_private.lock_device(p_token);
  if p_request is null or p_body is null or char_length(p_body) > 1500 then
    raise sqlstate 'PT400' using message = 'message_invalid';
  end if;
  clean_body := btrim(p_body, U&'\0009\000a\000b\000c\000d\0020\00a0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200a\2028\2029\202f\205f\3000\feff');
  if clean_body = '' then
    raise sqlstate 'PT400' using message = 'message_invalid';
  end if;
  select * into existing from g19_private.messages where device_id = device.id and request_id = p_request;
  if found then
    if existing.body <> clean_body then raise sqlstate 'PT409' using message = 'request_conflict'; end if;
    return existing.id::text;
  end if;
  if device.next_message_at > clock_timestamp() then
    raise sqlstate 'PT429' using message = 'message_rate_limit';
  end if;

  update g19_private.chat_revision set version = version + 1 where singleton = true;
  insert into g19_private.messages (device_id, request_id, body)
    values (device.id, p_request, clean_body) returning id into message_id;
  update g19_private.devices set next_message_at = clock_timestamp() + interval '2 seconds'
    where id = device.id;
  return message_id::text;
end;
$$;


ALTER FUNCTION public.g19_legacy_send(p_token text, p_request uuid, p_body text) OWNER TO postgres;

--
-- Name: g19_manual_duty_delivery_active(bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_manual_duty_delivery_active(p_notification bigint) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select exists(
    select 1 from g19_private.manual_duty_recipients m
    join g19_private.manual_duty_push job using (request_id)
    join g19_private.notification_inbox n on n.id = m.notification_id
    join g19_private.devices d on d.id = n.device_id and d.room = job.room and d.revoked_at is null
    join g19_private.rooms r on r.room = d.room and r.generation = d.generation
    join g19_private.push_subscriptions s on s.device_id = d.id
    join g19_private.push_delivery q on q.notification_id = n.id and q.endpoint = s.endpoint
    where m.notification_id = p_notification and m.outcome is null
      and not q.finished and q.lease is not null and n.received_at >= s.enabled_at
      and 'duties' = any(s.categories) and job.created_at >= now() - interval '3 minutes'
  );
$$;


ALTER FUNCTION public.g19_manual_duty_delivery_active(p_notification bigint) OWNER TO postgres;

--
-- Name: g19_missed_duties(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_missed_duties() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select coalesce(jsonb_agg(jsonb_build_object('room', room, 'startsOn', starts_on)
    order by starts_on, room), '[]'::jsonb)
  from g19_private.missed_duties;
$$;


ALTER FUNCTION public.g19_missed_duties() OWNER TO postgres;

--
-- Name: g19_my_devices(text, text, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_my_devices(p_token text, p_kind text DEFAULT NULL::text, p_browser text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  device g19_private.devices := g19_private.lock_device(p_token);
begin
  if p_browser is not null and device.browser_hash is null
     and g19_private.token_hash(p_browser) is not null then
    if exists (select 1 from g19_private.blocked_browsers
      where room = device.room and browser_hash = g19_private.token_hash(p_browser)) then
      raise sqlstate 'PT403' using message = 'browser_blocked';
    end if;
    update g19_private.devices set browser_hash = g19_private.token_hash(p_browser) where id = device.id;
  end if;
  if p_kind in ('phone', 'computer', 'other') and device.device_kind is distinct from p_kind then
    update g19_private.devices set device_kind = p_kind where id = device.id;
  end if;
  return (
    select jsonb_agg(jsonb_build_object('id', id, 'current', id = device.id,
      'kind', coalesce(device_kind, 'other'), 'createdAt', created_at) order by created_at, id)
    from g19_private.devices where room = device.room and generation = device.generation
      and revoked_at is null
  );
end;
$$;


ALTER FUNCTION public.g19_my_devices(p_token text, p_kind text, p_browser text) OWNER TO postgres;

--
-- Name: g19_notification_activity(text, uuid, boolean, bigint, bigint[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notification_activity(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices:=g19_private.lock_device(p_token);
begin
 delete from g19_private.notification_presence where device_id=actor.id and(active_until<=statement_timestamp() or(tab=p_tab and not p_active));
 if p_active then
  insert into g19_private.notification_presence(device_id,tab,active_since,active_until)
  values(actor.id,p_tab,statement_timestamp(),statement_timestamp()+interval '40 seconds')
  on conflict(device_id,tab) do update set active_until=excluded.active_until;
 end if;
 if p_active and cardinality(p_presented) between 1 and 50 then
  update g19_private.notification_inbox set presented_at=statement_timestamp()
  where device_id=actor.id and private_conversation_id is null and id=any(p_presented) and presented_at is null;
 end if;
 if p_active and p_seen>0 then
  update g19_private.notification_inbox set read_at=statement_timestamp()
  where device_id=actor.id and read_at is null and
    case when category='messages' and private_message_id is null then event_key::bigint end<=p_seen;
 end if;
end $$;


ALTER FUNCTION public.g19_notification_activity(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) OWNER TO postgres;

--
-- Name: g19_notification_activity_v2(text, uuid, boolean, bigint, bigint[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notification_activity_v2(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices;
begin
 perform public.g19_notification_activity(p_token,p_tab,p_active,p_seen,p_presented);
 actor:=g19_private.lock_device(p_token);
 if p_active and cardinality(p_presented) between 1 and 50 then
  update g19_private.notification_inbox n set presented_at=statement_timestamp()
  where n.device_id=actor.id and n.id=any(p_presented) and n.presented_at is null
  and n.private_conversation_id is not null and g19_private.private_readable(actor.id,n.private_conversation_id);
 end if;
end $$;


ALTER FUNCTION public.g19_notification_activity_v2(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) OWNER TO postgres;

--
-- Name: g19_notification_preferences(text, text[], boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notification_preferences(p_token text, p_categories text[], p_initialize boolean) RETURNS text[]
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  device g19_private.devices := g19_private.lock_device(p_token);
begin
  if p_categories is not null then
    if cardinality(p_categories) > 3 or not (p_categories <@ array['messages','announcements','duties']) then
      raise sqlstate 'PT400' using message = 'categories_invalid';
    end if;

    insert into g19_private.notification_preferences (room, generation, categories)
    values (device.room, device.generation, p_categories)
    on conflict (room, generation) do update set categories = excluded.categories
      where not coalesce(p_initialize, false);
  end if;

  return (select categories from g19_private.notification_preferences
    where room = device.room and generation = device.generation);
end;
$$;


ALTER FUNCTION public.g19_notification_preferences(p_token text, p_categories text[], p_initialize boolean) OWNER TO postgres;

--
-- Name: g19_notification_read(text, bigint, text[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notification_read(p_token text, p_id bigint, p_categories text[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices:=g19_private.lock_device(p_token);
begin
 update g19_private.notification_inbox set read_at=statement_timestamp()
 where device_id=actor.id and private_conversation_id is null and category=any(p_categories) and(p_id is null or id=p_id) and read_at is null;
end $$;


ALTER FUNCTION public.g19_notification_read(p_token text, p_id bigint, p_categories text[]) OWNER TO postgres;

--
-- Name: g19_notification_read_v2(text, bigint, text[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notification_read_v2(p_token text, p_id bigint, p_categories text[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices; selected record;
begin
 perform public.g19_notification_read(p_token,p_id,p_categories);actor:=g19_private.lock_device(p_token);
 if not coalesce('messages'=any(p_categories),false) then return; end if;
 if not exists(select 1 from g19_private.private_chat_settings where singleton and enabled) then return; end if;
 if p_id is not null then
  for selected in select n.private_conversation_id as conversation,m.seq as seen from g19_private.notification_inbox n
   join g19_private.private_messages m on m.id=n.private_message_id
   where n.id=p_id and n.device_id=actor.id and g19_private.private_readable(actor.id,n.private_conversation_id)
  loop perform g19_private.mark_private_read(actor,selected.conversation,selected.seen);end loop;
 else
  for selected in select member.conversation_id as conversation,max(m.seq) as seen
   from g19_private.private_members member join g19_private.private_current_period cp on(cp.room,cp.period_id)=(member.room,member.period_id)
   join g19_private.private_messages m on m.conversation_id=member.conversation_id
   where member.room=actor.room group by member.conversation_id order by member.conversation_id
  loop perform g19_private.mark_private_read(actor,selected.conversation,selected.seen);end loop;
 end if;
end $$;


ALTER FUNCTION public.g19_notification_read_v2(p_token text, p_id bigint, p_categories text[]) OWNER TO postgres;

--
-- Name: g19_notification_tick(jsonb, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notification_tick(p_announcements jsonb, p_duty_enabled boolean) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  insert into g19_private.notification_inbox (device_id, category, event_key, title, description, target, created_at, announcement_push_summary)
  select d.id, 'announcements', a.id, 'Ważne ogłoszenie', a.title,
    '#ogloszenie-' || a.id, a.published, a.summary
  from jsonb_to_recordset(p_announcements) as a(id text, title text, published timestamptz, expires timestamptz, summary text)
  cross join g19_private.devices d join g19_private.rooms r on r.room = d.room and r.generation = d.generation
  where d.revoked_at is null and a.published <= statement_timestamp()
    and (a.expires is null or a.expires > statement_timestamp())
    and a.published >= d.created_at
    and g19_private.notification_enabled(d.room, d.generation, 'announcements')
  on conflict (device_id, category, event_key) do nothing;

  if p_duty_enabled then
    insert into g19_private.notification_inbox (device_id, category, event_key, title, description, target, created_at)
    select d.id, 'duties', saturday::text, 'Twój dyżur sprzątania',
      'Pokój nr ' || duty_room || ' · najbliższy weekend', '#calendar-title',
      due_at
    from g19_private.devices d join g19_private.rooms r on r.room = d.room and r.generation = d.generation
    cross join g19_private.duty_reminder(statement_timestamp())
    where d.revoked_at is null and d.room = duty_room
      and g19_private.notification_enabled(d.room, d.generation, 'duties')
    on conflict (device_id, category, event_key) do nothing;
  end if;
end;
$$;


ALTER FUNCTION public.g19_notification_tick(p_announcements jsonb, p_duty_enabled boolean) OWNER TO postgres;

--
-- Name: g19_notifications(text, text[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notifications(p_token text, p_categories text[]) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
 select g19_private.inbox_snapshot(p_token,p_categories,false);
$$;


ALTER FUNCTION public.g19_notifications(p_token text, p_categories text[]) OWNER TO postgres;

--
-- Name: g19_notifications_v2(text, text[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_notifications_v2(p_token text, p_categories text[]) RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
 select g19_private.inbox_snapshot(p_token,p_categories,coalesce((select enabled from g19_private.private_chat_settings where singleton),false));
$$;


ALTER FUNCTION public.g19_notifications_v2(p_token text, p_categories text[]) OWNER TO postgres;

--
-- Name: g19_pair_cancel(text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_pair_cancel(p_secret text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  request g19_private.pairings;
  current_generation integer;
begin
  select * into request from g19_private.pairings where claim_hash = g19_private.token_hash(p_secret);
  if not found then return jsonb_build_object('state', 'expired'); end if;
  select generation into current_generation from g19_private.rooms where room = request.room for share;
  select * into request from g19_private.pairings where id = request.id for update;
  if not found or request.expires_at <= clock_timestamp() then
    return jsonb_build_object('state', 'expired');
  end if;
  if current_generation <> request.generation then
    return jsonb_build_object('state', 'cancelled');
  end if;
  if request.state in ('pending', 'approved') then
    update g19_private.pairings set state = 'cancelled' where id = request.id returning * into request;
  end if;
  return jsonb_build_object('state', request.state);
end;
$$;


ALTER FUNCTION public.g19_pair_cancel(p_secret text) OWNER TO postgres;

--
-- Name: g19_pair_claim(text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_pair_claim(p_secret text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  request g19_private.pairings;
  target g19_private.rooms;
  new_device uuid;
  token text;
begin
  select * into request from g19_private.pairings where claim_hash = g19_private.token_hash(p_secret);
  if not found then return jsonb_build_object('state', 'expired'); end if;
  select * into target from g19_private.rooms where room = request.room for update;
  select * into request from g19_private.pairings where id = request.id for update;
  if not found or request.expires_at <= clock_timestamp() then return jsonb_build_object('state', 'expired'); end if;
  if exists (select 1 from g19_private.blocked_browsers
             where room = request.room and browser_hash = request.browser_hash) then
    perform g19_private.record_blocked_attempt(request.room, target.generation, request.browser_hash);
    return jsonb_build_object('state', 'cancelled');
  end if;
  if target.generation <> request.generation or not target.occupied then
    return jsonb_build_object('state', 'cancelled');
  end if;
  if request.state in ('approved', 'claimed') then
    token := encode(sha256(convert_to(p_secret || request.claim_nonce::text, 'UTF8')), 'hex');
  end if;
  if request.state = 'claimed' and not exists (
    select 1 from g19_private.devices where id = request.device_id and revoked_at is null
  ) then
    return jsonb_build_object('state', 'cancelled');
  end if;
  if request.state = 'approved' then
    if g19_private.active_devices(request.room, request.generation) >= 2 then
      return jsonb_build_object('state', 'device_limit');
    end if;
    insert into g19_private.devices (room, generation, token_hash, browser_hash)
      values (request.room, request.generation, g19_private.token_hash(token), request.browser_hash) returning id into new_device;
    update g19_private.pairings set state = 'claimed', device_id = new_device where id = request.id;
    request.state := 'claimed';
  end if;
  return jsonb_build_object('state', request.state, 'token', token, 'room', request.room);
end;
$$;


ALTER FUNCTION public.g19_pair_claim(p_secret text) OWNER TO postgres;

--
-- Name: g19_pair_decide(text, text, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_pair_decide(p_token text, p_code text, p_approve boolean) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
declare
  device g19_private.devices;
  request g19_private.pairings;
  checked_at timestamptz := clock_timestamp();
  bucket g19_private.pair_attempts;
begin
  device := g19_private.lock_device_room(p_token);
  insert into g19_private.pair_attempts (room, generation, window_start, attempts)
    values (device.room, device.generation, checked_at, 0)
    on conflict (room) do nothing;
  select * into bucket from g19_private.pair_attempts where room = device.room for update;
  checked_at := clock_timestamp();
  if bucket.generation <> device.generation or bucket.window_start <= checked_at - interval '1 minute' then
    bucket.generation := device.generation;
    bucket.window_start := checked_at;
    bucket.attempts := 0;
  end if;
  if bucket.attempts >= 6 then
    return jsonb_build_object('state', 'rate_limited');
  end if;
  update g19_private.pair_attempts set generation = bucket.generation,
    window_start = bucket.window_start, attempts = bucket.attempts + 1 where room = device.room;

  -- Return failed attempts as results so the counter is committed.
  if p_code is null or p_code !~ '^[0-9]{6}$' or p_approve is null then
    return jsonb_build_object('state', 'unavailable');
  end if;
  select * into request from g19_private.pairings
    where numeric_code = p_code and room = device.room and generation = device.generation for update;
  if not found or request.state <> 'pending' or request.expires_at <= clock_timestamp() then
    return jsonb_build_object('state', 'unavailable');
  end if;
  if p_approve and g19_private.active_devices(device.room, device.generation) + (
    select count(*) from g19_private.pairings
    where room = device.room and generation = device.generation
      and state = 'approved' and expires_at > clock_timestamp()
  ) >= 2 then
    return jsonb_build_object('state', 'device_limit');
  end if;
  update g19_private.pairings set state = case when p_approve then 'approved' else 'rejected' end
    where id = request.id returning * into request;
  return jsonb_build_object('state', request.state);
end;
$_$;


ALTER FUNCTION public.g19_pair_decide(p_token text, p_code text, p_approve boolean) OWNER TO postgres;

--
-- Name: g19_pair_start(integer, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_pair_start(p_room integer, p_browser text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  target g19_private.rooms;
  request g19_private.pairings;
  secret text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  random_bytes bytea;
  sample integer;
  code text;
begin
  select * into target from g19_private.rooms where room = p_room for update;
  if not found or not target.occupied then raise sqlstate 'PT409' using message = 'room_free'; end if;
  if p_browser is not null and g19_private.token_hash(p_browser) is null then
    raise sqlstate 'PT400' using message = 'browser_invalid';
  end if;
  if exists (select 1 from g19_private.blocked_browsers
      where room = p_room and browser_hash = g19_private.token_hash(p_browser)) then
    perform g19_private.record_blocked_attempt(target.room, target.generation, g19_private.token_hash(p_browser));
    perform set_config('response.status', '403', true);
    return jsonb_build_object('message', 'browser_blocked');
  end if;
  if g19_private.active_devices(target.room, target.generation) >= 2 then
    raise sqlstate 'PT409' using message = 'device_limit';
  end if;
  if (select count(*) from g19_private.pairings where room = p_room
      and created_at > clock_timestamp() - interval '1 minute') >= 12 then
    raise sqlstate 'PT429' using message = 'pair_rate_limit';
  end if;
  delete from g19_private.pairings where room = p_room and expires_at < clock_timestamp() - interval '1 day';

  for attempt in 1..32 loop
    -- Draw 24 random bits and reject the incomplete range to avoid modulo bias.
    random_bytes := uuid_send(gen_random_uuid());
    sample := get_byte(random_bytes, 0) * 65536 + get_byte(random_bytes, 1) * 256 + get_byte(random_bytes, 2);
    continue when sample >= 16000000;
    code := lpad((sample % 1000000)::text, 6, '0');
    insert into g19_private.pairings (room, generation, claim_hash, numeric_code, browser_hash)
      values (p_room, target.generation, g19_private.token_hash(secret), code, g19_private.token_hash(p_browser))
      on conflict (numeric_code) do nothing returning * into request;
    if found then
      return jsonb_build_object('code', code, 'secret', secret, 'room', p_room,
        'expiresAt', request.expires_at, 'serverNow', clock_timestamp());
    end if;
  end loop;
  raise sqlstate 'PT503' using message = 'pair_code_unavailable';
end;
$$;


ALTER FUNCTION public.g19_pair_start(p_room integer, p_browser text) OWNER TO postgres;

--
-- Name: g19_private_activity(text, uuid, uuid, bigint, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_private_activity(p_token text, p_tab uuid, p_conversation uuid, p_seen_seq bigint, p_active boolean) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices;
begin
 perform g19_private.require_private_enabled();perform g19_private.require_private_conversation(p_token,p_conversation);
 actor:=g19_private.lock_device(p_token);
 if p_tab is null or p_active is null then raise sqlstate 'PT400' using message='activity_invalid'; end if;
 delete from g19_private.private_presence where device_id=actor.id and(tab=p_tab or active_until<=statement_timestamp());
 if p_active then
  perform g19_private.mark_private_read(actor,p_conversation,p_seen_seq);
  if g19_private.private_writable(p_conversation) then
   insert into g19_private.private_presence(device_id,tab,conversation_id,active_since,active_until)
   values(actor.id,p_tab,p_conversation,statement_timestamp(),statement_timestamp()+interval '40 seconds');
  end if;
 end if;
end $$;


ALTER FUNCTION public.g19_private_activity(p_token text, p_tab uuid, p_conversation uuid, p_seen_seq bigint, p_active boolean) OWNER TO postgres;

--
-- Name: g19_private_archive(text, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_private_archive(p_token text, p_before uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices; own_period uuid; result jsonb;
begin
 perform g19_private.require_private_enabled();actor:=g19_private.lock_device(p_token);
 select period_id into own_period from g19_private.private_current_period where room=actor.room;
 with eligible as materialized (
 select c.id,peer.room as peer_room,peer_period.ended_at as closed_at,last_message.body,last_message.created_at
 from g19_private.private_members mine join g19_private.private_conversations c on c.id=mine.conversation_id
 join g19_private.private_members peer on peer.conversation_id=c.id and peer.room<>actor.room
 join g19_private.private_periods peer_period on peer_period.id=peer.period_id
 left join lateral(select body,created_at from g19_private.private_messages where conversation_id=c.id order by seq desc limit 1) last_message on true
 where mine.room=actor.room and mine.period_id=own_period and peer_period.ended_at is not null
 ), page as materialized(select * from eligible where p_before is null or (closed_at,id)<(select closed_at,id from eligible where id=p_before) order by closed_at desc,id desc limit 41),
 shown as(select * from page order by closed_at desc,id desc limit 40)
 select jsonb_build_object('items',coalesce(jsonb_agg(jsonb_build_object('id',id,'room',peer_room,'closedAt',closed_at,'readOnly',true,
 'lastMessage',left(body,120),'lastAt',created_at,'unread',g19_private.private_unread(actor.room,own_period,id)) order by closed_at desc,id desc),'[]'::jsonb),
 'hasOlder',(select count(*)>40 from page)) into result from shown;
 return result;
end $$;


ALTER FUNCTION public.g19_private_archive(p_token text, p_before uuid) OWNER TO postgres;

--
-- Name: g19_private_delivery_active(bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_private_delivery_active(p_notification bigint) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
 select exists(select 1 from g19_private.notification_inbox n
 join g19_private.devices d on d.id=n.device_id
 join g19_private.private_messages m on m.id=n.private_message_id and m.conversation_id=n.private_conversation_id
 where n.id=p_notification and d.room<>m.sender_room and n.read_at is null and n.presented_at is null
 and g19_private.private_readable(d.id,n.private_conversation_id) and g19_private.private_writable(n.private_conversation_id)
 and(select enabled from g19_private.private_chat_settings where singleton));
$$;


ALTER FUNCTION public.g19_private_delivery_active(p_notification bigint) OWNER TO postgres;

--
-- Name: g19_private_list(text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_private_list(p_token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices; own_period uuid; items jsonb; archived bigint; archive_unread bigint;
begin
 perform g19_private.require_private_enabled();actor:=g19_private.lock_device(p_token);
 select period_id into own_period from g19_private.private_current_period where room=actor.room;
 select jsonb_agg(jsonb_build_object('room',peer.room,'peerPeriod',peer_period.period_id,'canSend',peer.occupied,
  'conversation',c.id,'lastMessage',left(last_message.body,120),'lastAt',last_message.created_at,
  'unread',case when c.id is null then 0 else g19_private.private_unread(actor.room,own_period,c.id) end)
  order by last_message.created_at desc nulls last,peer.room) into items
 from g19_private.rooms peer join g19_private.private_current_period peer_period using(room)
 left join g19_private.private_conversations c on
  (c.room_low,c.period_low,c.room_high,c.period_high)=(least(actor.room,peer.room),case when actor.room<peer.room then own_period else peer_period.period_id end,
    greatest(actor.room,peer.room),case when actor.room<peer.room then peer_period.period_id else own_period end)
 left join lateral(select body,created_at from g19_private.private_messages where conversation_id=c.id order by seq desc limit 1) last_message on true
 where peer.room<>actor.room;
 select count(*),coalesce(sum(g19_private.private_unread(actor.room,own_period,m.conversation_id)),0) into archived,archive_unread
 from g19_private.private_members m where m.room=actor.room and m.period_id=own_period and not g19_private.private_writable(m.conversation_id);
 return jsonb_build_object('room',actor.room,'period',own_period,'items',coalesce(items,'[]'::jsonb),'archiveCount',archived,'archiveUnread',archive_unread,
  'unread',archive_unread+coalesce((select sum((i->>'unread')::bigint) from jsonb_array_elements(items)i),0));
end $$;


ALTER FUNCTION public.g19_private_list(p_token text) OWNER TO postgres;

--
-- Name: g19_private_message(text, uuid, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_private_message(p_token text, p_conversation uuid, p_message uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare sequence bigint;
begin
 perform g19_private.require_private_enabled();perform g19_private.require_private_conversation(p_token,p_conversation);
 select seq into sequence from g19_private.private_messages where conversation_id=p_conversation and id=p_message;
 if not found then raise sqlstate 'PT404' using message='reply_unavailable'; end if;
 return public.g19_private_read(p_token,p_conversation,sequence+20,null)||jsonb_build_object('focusId',p_message,'before',(sequence+20)::text);
end $$;


ALTER FUNCTION public.g19_private_message(p_token text, p_conversation uuid, p_message uuid) OWNER TO postgres;

--
-- Name: g19_private_read(text, uuid, bigint, bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_private_read(p_token text, p_conversation uuid, p_before_seq bigint DEFAULT NULL::bigint, p_revision bigint DEFAULT NULL::bigint) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices; conversation g19_private.private_conversations; result jsonb; own_period uuid;
begin
 perform g19_private.require_private_enabled();conversation:=g19_private.require_private_conversation(p_token,p_conversation);
 actor:=g19_private.lock_device(p_token);select period_id into own_period from g19_private.private_current_period where room=actor.room;
 if p_before_seq is not null and p_before_seq<=0 then raise sqlstate 'PT400' using message='invalid_message_cursor'; end if;
 with page as materialized(select * from g19_private.private_messages where conversation_id=p_conversation and(p_before_seq is null or seq<p_before_seq) order by seq desc limit 41),
 entries as(select * from page order by seq desc limit 40)
 select jsonb_build_object('messages',coalesce(jsonb_agg(jsonb_build_object('id',m.id,'seq',m.seq::text,'room',m.sender_room,'mine',m.sender_room=actor.room,'body',m.body,'createdAt',m.created_at,
 'reply',case when original.id is null then null else jsonb_build_object('id',original.id,'room',original.sender_room,'body',left(original.body,160)) end) order by m.seq),'[]'::jsonb),
 'hasOlder',(select count(*)>40 from page)) into result from entries m left join g19_private.private_messages original on original.conversation_id=m.conversation_id and original.id=m.reply_to;
 return result||jsonb_build_object('conversation',p_conversation,'room',actor.room,'peerRoom',case when actor.room=conversation.room_low then conversation.room_high else conversation.room_low end,
 'revision',conversation.revision::text,'readOnly',not g19_private.private_writable(p_conversation),'unread',g19_private.private_unread(actor.room,own_period,p_conversation));
end $$;


ALTER FUNCTION public.g19_private_read(p_token text, p_conversation uuid, p_before_seq bigint, p_revision bigint) OWNER TO postgres;

--
-- Name: g19_private_send(text, integer, uuid, uuid, text, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_private_send(p_token text, p_peer integer, p_expected_peer_period uuid, p_request uuid, p_body text, p_reply uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare actor g19_private.devices; own_room smallint; own_period uuid; peer_period uuid; conversation g19_private.private_conversations;
 existing g19_private.private_messages; clean text:=g19_private.clean_message(p_body); message_id uuid; sequence bigint;
begin
 perform g19_private.require_private_enabled();
 select room into own_room from g19_private.devices where token_hash=g19_private.token_hash(p_token);
 if own_room is null then raise sqlstate 'PT401' using message='device_invalid'; end if;
 if p_peer is null or p_peer not between 1 and 4 or p_peer=own_room or p_expected_peer_period is null or p_request is null then raise sqlstate 'PT400' using message='private_peer_invalid'; end if;
 perform 1 from g19_private.rooms where room in(own_room,p_peer) order by room for share;
 actor:=g19_private.lock_device(p_token);
 select cp.period_id into peer_period from g19_private.private_current_period cp join g19_private.rooms r using(room) where cp.room=p_peer and r.occupied;
 select period_id into own_period from g19_private.private_current_period where room=own_room;
 if peer_period is distinct from p_expected_peer_period then raise sqlstate 'PT409' using message='private_context_changed'; end if;
 select * into existing from g19_private.private_messages where device_id=actor.id and request_id=p_request;
 if found then
  select * into conversation from g19_private.private_conversations where id=existing.conversation_id;
  perform g19_private.require_writable_private_conversation(p_token,conversation.id);
  if existing.body<>clean or existing.reply_to is distinct from p_reply or not exists(select 1 from g19_private.private_members where conversation_id=conversation.id and room=p_peer and period_id=peer_period) then raise sqlstate 'PT409' using message='request_conflict'; end if;
  return jsonb_build_object('id',existing.id,'conversation',conversation.id,'seq',existing.seq::text);
 end if;
 if actor.next_message_at>clock_timestamp() then raise sqlstate 'PT429' using message='message_rate_limit'; end if;
 insert into g19_private.private_conversations(room_low,period_low,room_high,period_high)
 values(least(own_room,p_peer),case when own_room<p_peer then own_period else peer_period end,greatest(own_room,p_peer),case when own_room<p_peer then peer_period else own_period end)
 on conflict(room_low,period_low,room_high,period_high) do nothing;
 select * into conversation from g19_private.private_conversations
 where (room_low,period_low,room_high,period_high)=(least(own_room,p_peer),case when own_room<p_peer then own_period else peer_period end,greatest(own_room,p_peer),case when own_room<p_peer then peer_period else own_period end) for update;
 perform g19_private.require_writable_private_conversation(p_token,conversation.id);
 if p_reply is not null and not exists(select 1 from g19_private.private_messages where id=p_reply and conversation_id=conversation.id
  and sender_room=p_peer and sender_period=peer_period) then raise sqlstate 'PT404' using message='reply_unavailable'; end if;
 update g19_private.private_conversations set revision=revision+1 where id=conversation.id returning revision into sequence;
 insert into g19_private.private_messages(conversation_id,seq,device_id,sender_room,sender_period,request_id,body,reply_to)
 values(conversation.id,sequence,actor.id,own_room,own_period,p_request,clean,p_reply) returning id into message_id;
 update g19_private.devices set next_message_at=clock_timestamp()+interval '2 seconds' where id=actor.id;
 return jsonb_build_object('id',message_id,'conversation',conversation.id,'seq',sequence::text);
end $$;


ALTER FUNCTION public.g19_private_send(p_token text, p_peer integer, p_expected_peer_period uuid, p_request uuid, p_body text, p_reply uuid) OWNER TO postgres;

--
-- Name: g19_public_announcements(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_public_announcements() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id, 'title', a.title, 'body', g19_private.announcement_plain_text(a.content),
    'content', a.content, 'publishedAt', a.published_at, 'expiresAt', a.expires_at,
    'version', a.content_version, 'legacyHideKey', a.legacy_hide_key
  ) order by a.published_at desc, a.id), '[]'::jsonb)
  from g19_private.announcements a
  where a.state = 'published' and a.published_at <= statement_timestamp()
    and (a.expires_at is null or a.expires_at > statement_timestamp());
$$;


ALTER FUNCTION public.g19_public_announcements() OWNER TO postgres;

--
-- Name: g19_push_finish(bigint, uuid, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_push_finish(p_id bigint, p_lease uuid, p_outcome text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  sent_endpoint text;
  manual boolean;
  recipient uuid;
begin
  if p_outcome is null or p_outcome not in ('sent','gone','retry','failed') then
    raise sqlstate 'PT400' using message = 'delivery_outcome_invalid';
  end if;
  select exists(select 1 from g19_private.manual_duty_recipients where notification_id = p_id) into manual;
  if manual and p_outcome = 'retry' then p_outcome := 'failed'; end if;
  update g19_private.push_delivery set finished = p_outcome <> 'retry' or attempts >= 5,
    next_attempt_at = now() + make_interval(mins => attempts * 3), lease = null
    where notification_id = p_id and lease = p_lease returning endpoint into sent_endpoint;
  if not found then return; end if;
  if manual then
    update g19_private.manual_duty_recipients set outcome = p_outcome
    where notification_id = p_id;
  end if;
  if p_outcome = 'gone' then
    select device_id into recipient from g19_private.notification_inbox where id = p_id;
    delete from g19_private.push_subscriptions where device_id = recipient and endpoint = sent_endpoint;
  end if;
end;
$$;


ALTER FUNCTION public.g19_push_finish(p_id bigint, p_lease uuid, p_outcome text) OWNER TO postgres;

--
-- Name: g19_push_status(text, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_push_status(p_token text, p_endpoint text) RETURNS text[]
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  device g19_private.devices := g19_private.lock_device(p_token);
begin
  return (select categories from g19_private.push_subscriptions
    where device_id = device.id and endpoint = p_endpoint);
end;
$$;


ALTER FUNCTION public.g19_push_status(p_token text, p_endpoint text) OWNER TO postgres;

--
-- Name: g19_push_subscription(text, text, text, text, text[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_push_subscription(p_token text, p_endpoint text, p_p256dh text, p_auth text, p_categories text[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
declare
  device g19_private.devices := g19_private.lock_device(p_token);
begin
  if p_endpoint is null then
    delete from g19_private.push_subscriptions where device_id = device.id;
    return;
  end if;
  -- Only known browser push services. Never send to a caller-selected host.
  if length(p_endpoint) > 2048
     or p_endpoint !~ '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|([a-z0-9-]+\.)?push\.apple\.com|([a-z0-9-]+\.)?notify\.windows\.com)/[^[:space:]#]+$'
     or p_p256dh is null or p_p256dh !~ '^[A-Za-z0-9_-]{87}$'
     or p_auth is null or p_auth !~ '^[A-Za-z0-9_-]{22}$'
     or p_categories is null or cardinality(p_categories) not between 1 and 3
     or not (p_categories <@ array['messages','announcements','duties']) then
    raise sqlstate 'PT400' using message = 'subscription_invalid';
  end if;

  insert into g19_private.push_subscriptions (device_id, endpoint, p256dh, auth, categories)
    values (device.id, p_endpoint, p_p256dh, p_auth, p_categories)
  on conflict (device_id) do update set endpoint = excluded.endpoint, p256dh = excluded.p256dh,
    auth = excluded.auth, categories = excluded.categories,
    enabled_at = case when push_subscriptions.endpoint = excluded.endpoint then push_subscriptions.enabled_at
                      else excluded.enabled_at end;
end;
$_$;


ALTER FUNCTION public.g19_push_subscription(p_token text, p_endpoint text, p_p256dh text, p_auth text, p_categories text[]) OWNER TO postgres;

--
-- Name: g19_push_take(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_push_take() RETURNS jsonb
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
 with available as (
  select n.id,n.event_key,s.endpoint,s.p256dh,s.auth,n.title,n.category,n.target,n.description,n.announcement_push_summary,n.private_conversation_id,n.private_message_id,job.request_id as manual_request,job.room as manual_room,job.starts_on as manual_date,job.missed as manual_missed
  from g19_private.notification_inbox n join g19_private.push_subscriptions s using(device_id)
  join g19_private.devices d on d.id=n.device_id and d.revoked_at is null
  join g19_private.rooms r on r.room=d.room and r.generation=d.generation
  left join g19_private.push_delivery q on q.notification_id=n.id
  left join g19_private.manual_duty_recipients manual on manual.notification_id=n.id
  left join g19_private.manual_duty_push job on job.request_id=manual.request_id
  where n.category=any(s.categories) and(n.category<>'announcements' or g19_private.announcement_is_active(n.event_key,true))
  and(n.private_message_id is null or public.g19_private_delivery_active(n.id))
  and n.received_at>=s.enabled_at
  and ((job.request_id is not null and d.room=job.room and manual.outcome is null
     and q.notification_id is null and job.created_at>=now()-interval '3 minutes')
   or (job.request_id is null and n.read_at is null and n.presented_at is null
  and(case when n.private_message_id is null then not exists(select 1 from g19_private.notification_presence presence where presence.device_id=n.device_id and presence.active_until>statement_timestamp() and presence.active_since<=n.received_at)
   else not exists(select 1 from g19_private.private_presence presence where presence.device_id=n.device_id and presence.conversation_id=n.private_conversation_id and presence.active_until>statement_timestamp() and presence.active_since<=n.received_at) end)
  and n.received_at>=now()-interval '12 hours' and(q.notification_id is null or(not q.finished and q.attempts<5 and q.next_attempt_at<=now()))))
  order by n.created_at limit 12 for update of n skip locked
 ), claimed as (
  insert into g19_private.push_delivery(notification_id,attempts,next_attempt_at,lease,endpoint)
  select id,1,now()+interval '3 minutes',gen_random_uuid(),endpoint from available
  on conflict(notification_id) do update set attempts=push_delivery.attempts+1,next_attempt_at=now()+interval '3 minutes',lease=gen_random_uuid(),endpoint=excluded.endpoint
   where not push_delivery.finished and push_delivery.attempts<5 and push_delivery.next_attempt_at<=now()
  returning notification_id,lease
 )
 select coalesce(jsonb_agg(jsonb_build_object('id',a.id::text,'lease',c.lease,'endpoint',a.endpoint,'p256dh',a.p256dh,'auth',a.auth,
 'title',a.title,'category',a.category,'target',a.target,'room',coalesce(private_author.sender_room,author.room),'message',m.body,
  'kind',case when a.manual_request is not null then 'manual_duty' when a.private_message_id is not null then 'private' else 'general' end,
 'manual_duty_room',a.manual_room,'manual_duty_date',a.manual_date,'manual_duty_missed',a.manual_missed,
 'duty_saturday',case when a.category='duties' then a.event_key end,
 'announcement_title',case when a.category='announcements' then a.description end,'announcement_summary',a.announcement_push_summary)),'[]'::jsonb)
 from claimed c join available a on a.id=c.notification_id
 left join g19_private.messages m on m.id=case when a.category='messages' and a.private_message_id is null then a.event_key::bigint end
 left join g19_private.devices author on author.id=m.device_id
 left join g19_private.private_messages private_author on private_author.id=a.private_message_id;
$$;


ALTER FUNCTION public.g19_push_take() OWNER TO postgres;

--
-- Name: g19_react(text, bigint, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_react(p_token text, p_message bigint, p_vote integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  device g19_private.devices;
  existing_vote smallint;
begin
  device := g19_private.lock_device(p_token);
  if p_vote is null or p_vote not in (-1, 0, 1)
    or not exists (select 1 from g19_private.messages where id = p_message) then
    raise sqlstate 'PT400' using message = 'reaction_invalid';
  end if;
  if exists (
    select 1 from g19_private.messages m join g19_private.devices author on author.id = m.device_id
    where m.id = p_message and author.room = device.room and author.generation = device.generation
  ) then
    raise sqlstate 'PT403' using message = 'own_message';
  end if;
  -- Serialize cross-device changes before reading this resident's current reaction.
  perform 1 from g19_private.chat_revision where singleton = true for update;
  select vote into existing_vote from g19_private.reactions
    where message_id = p_message and room = device.room and generation = device.generation;
  if coalesce(existing_vote, 0) = p_vote then return; end if;
  if device.next_reaction_at > clock_timestamp() then
    raise sqlstate 'PT429' using message = 'reaction_rate_limit';
  end if;

  update g19_private.chat_revision set version = version + 1 where singleton = true;
  if p_vote = 0 then
    delete from g19_private.reactions where message_id = p_message and room = device.room and generation = device.generation;
  else
    insert into g19_private.reactions (message_id, room, generation, vote)
      values (p_message, device.room, device.generation, p_vote)
      on conflict (message_id, room, generation) do update set vote = excluded.vote;
  end if;
  update g19_private.devices set next_reaction_at = clock_timestamp() + interval '400 milliseconds'
    where id = device.id;
end;
$$;


ALTER FUNCTION public.g19_react(p_token text, p_message bigint, p_vote integer) OWNER TO postgres;

--
-- Name: g19_read(text, bigint, bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_read(p_token text, p_before bigint DEFAULT NULL::bigint, p_version bigint DEFAULT NULL::bigint) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare result jsonb:=public.g19_legacy_read(p_token,p_before,p_version);
begin
 if coalesce((result->>'unchanged')::boolean,false) then return result; end if;
 return jsonb_set(result,'{messages}',coalesce((
  select jsonb_agg(entry.value || jsonb_build_object('authorPeriod',current_period.period_id,'canPrivate',coalesce(m.sender_period=current_period.period_id, sender.revoked_at is null and sender.generation=sender_room.generation),'reply',case when original.id is null then null else
   jsonb_build_object('id',original.id::text,'room',author.room,'body',left(original.body,160)) end) order by entry.ordinality)
  from jsonb_array_elements(result->'messages') with ordinality entry(value,ordinality)
  join g19_private.messages m on m.id=(entry.value->>'id')::bigint
  join g19_private.devices sender on sender.id=m.device_id
  join g19_private.rooms sender_room on sender_room.room=sender.room
  join g19_private.private_current_period current_period on current_period.room=sender.room
  left join g19_private.messages original on original.id=m.reply_to
  left join g19_private.devices author on author.id=original.device_id
 ),'[]'::jsonb));
end $$;


ALTER FUNCTION public.g19_read(p_token text, p_before bigint, p_version bigint) OWNER TO postgres;

--
-- Name: g19_revoke_device(text, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_revoke_device(p_token text, p_device uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  device g19_private.devices := g19_private.lock_device_room(p_token);
begin
  update g19_private.devices set revoked_at = clock_timestamp(), revoke_reason = 'resident'
    where id = p_device and room = device.room and generation = device.generation and revoked_at is null;
  if not found then raise sqlstate 'PT404' using message = 'device_not_found'; end if;
  if p_device = device.id then
    update g19_private.pairings set state = 'cancelled'
      where room = device.room and generation = device.generation and state in ('pending','approved');
  end if;
  perform g19_private.release_empty_room(device.room, device.generation);
  delete from g19_private.notification_presence where device_id = p_device;
  update g19_private.chat_revision set version = version + 1 where singleton = true;
end;
$$;


ALTER FUNCTION public.g19_revoke_device(p_token text, p_device uuid) OWNER TO postgres;

--
-- Name: g19_rooms(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_rooms() RETURNS TABLE(room smallint, occupied boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select room, occupied from g19_private.rooms order by room;
$$;


ALTER FUNCTION public.g19_rooms() OWNER TO postgres;

--
-- Name: g19_send(text, uuid, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_send(p_token text, p_request uuid, p_body text) RETURNS text
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO ''
    AS $$
 select public.g19_send_reply(p_token,p_request,p_body,null);
$$;


ALTER FUNCTION public.g19_send(p_token text, p_request uuid, p_body text) OWNER TO postgres;

--
-- Name: g19_send_reply(text, uuid, text, bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_send_reply(p_token text, p_request uuid, p_body text, p_reply bigint) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
 actor g19_private.devices;
 own_room smallint;
 author_room smallint;
 clean text;
 existing g19_private.messages;
 result text;
begin
 if p_reply is not null then
  select room into own_room from g19_private.devices where token_hash=g19_private.token_hash(p_token);
  select d.room into author_room from g19_private.messages m
   join g19_private.devices d on d.id=m.device_id where m.id=p_reply;
  -- Match private sends: lock both rooms in room order before taking a device lock.
  -- A release must finish before eligibility is read, or wait for this send to finish.
  perform 1 from g19_private.rooms where room in(own_room,author_room) order by room for share;
 end if;
 actor:=g19_private.lock_device(p_token);
 clean:=g19_private.clean_message(p_body);
 if p_request is null then raise sqlstate 'PT400' using message='message_invalid'; end if;
 select * into existing from g19_private.messages where device_id=actor.id and request_id=p_request;
 if found then
  if existing.body is distinct from clean or existing.reply_to is distinct from p_reply then raise sqlstate 'PT409' using message='request_conflict'; end if;
  return existing.id::text;
 end if;
 if p_reply is not null and not exists (
  select 1 from g19_private.messages m
  join g19_private.devices d on d.id=m.device_id
  join g19_private.rooms r on r.room=d.room and r.occupied
  join g19_private.private_current_period cp on cp.room=r.room
  join g19_private.private_periods period on period.id=cp.period_id and period.ended_at is null
  where m.id=p_reply and d.room=author_room and d.room<>actor.room and d.generation=r.generation
    -- For messages predating period tracking, only an active original device can prove continuity.
    and case when m.sender_period is null then d.revoked_at is null else m.sender_period=cp.period_id end
 ) then raise sqlstate 'PT404' using message='reply_unavailable'; end if;
 result:=public.g19_legacy_send(p_token,p_request,clean);
 update g19_private.messages set reply_to=p_reply, sender_period=(select period_id from g19_private.private_current_period where room=actor.room) where id=result::bigint and device_id=actor.id;
 return result;
end $$;


ALTER FUNCTION public.g19_send_reply(p_token text, p_request uuid, p_body text, p_reply bigint) OWNER TO postgres;

--
-- Name: g19_web_admin_announcements(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_announcements() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  perform g19_private.require_web_admin();
  return (select coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id, 'title', a.title, 'content', a.content,
    'summary', left(regexp_replace(g19_private.announcement_plain_text(a.content), '[[:space:]]+', ' ', 'g'), 160),
    'status', case when a.state = 'published' and a.expires_at <= statement_timestamp()
                  then 'expired' else a.state end,
    'publishedAt', a.published_at, 'expiresAt', a.expires_at, 'endsOn', a.ends_on,
    'displayEndsOn', case when a.expires_at is not null then
      ((a.expires_at - interval '1 microsecond') at time zone 'Europe/Warsaw')::date end,
    'updatedAt', a.updated_at, 'withdrawnAt', a.withdrawn_at, 'revision', a.revision
  ) order by a.updated_at desc, a.id), '[]'::jsonb) from g19_private.announcements a where a.deleted_at is null);
end;
$$;


ALTER FUNCTION public.g19_web_admin_announcements() OWNER TO postgres;

--
-- Name: g19_web_admin_delete_announcement(text, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_delete_announcement(p_id text, p_revision integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  actor uuid := g19_private.require_web_admin();
  stamp timestamptz := statement_timestamp();
begin
  update g19_private.announcements a
     set deleted_at = stamp, changed_by = actor, updated_at = stamp, revision = a.revision + 1
   where a.id = p_id and a.revision = p_revision and a.deleted_at is null
     and (a.state = 'withdrawn' or (a.state = 'published' and a.expires_at <= stamp));
  if not found then raise sqlstate 'PT409' using message = 'announcement_changed'; end if;
end;
$$;


ALTER FUNCTION public.g19_web_admin_delete_announcement(p_id text, p_revision integer) OWNER TO postgres;

--
-- Name: g19_web_admin_detach(integer, integer, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_detach(p_room integer, p_generation integer, p_device uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  actor uuid := g19_private.require_web_admin();
  room_generation integer;
  identity_hash bytea;
begin
  select generation into room_generation from g19_private.rooms where room = p_room for update;
  if not found or room_generation is distinct from p_generation then
    raise sqlstate 'PT409' using message = 'room_changed';
  end if;
  update g19_private.devices set revoked_at = clock_timestamp(), revoke_reason = 'admin'
    where id = p_device and room = p_room and generation = room_generation and revoked_at is null
    returning browser_hash into identity_hash;
  if not found then raise sqlstate 'PT409' using message = 'room_changed'; end if;
  if identity_hash is not null then
    insert into g19_private.blocked_browsers (room, browser_hash) values (p_room, identity_hash)
      on conflict do nothing;
  end if;
  delete from g19_private.notification_presence where device_id = p_device;
  perform g19_private.release_empty_room(p_room::smallint, room_generation);
  update g19_private.chat_revision set version = version + 1 where singleton = true;
  insert into g19_private.room_reset_audit
    (room, generation, result, devices_revoked, action, auth_user_id)
    values (p_room, room_generation, 'revoked', 1, 'detach_device', actor);
end;
$$;


ALTER FUNCTION public.g19_web_admin_detach(p_room integer, p_generation integer, p_device uuid) OWNER TO postgres;

--
-- Name: g19_web_admin_duty_push_request(uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_duty_push_request(p_request_id uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  perform g19_private.require_web_admin();
  return g19_private.manual_duty_result(coalesce(
    (select a.job_id from g19_private.manual_duty_push_aliases a where a.request_id = p_request_id),
    p_request_id
  ));
end;
$$;


ALTER FUNCTION public.g19_web_admin_duty_push_request(p_request_id uuid) OWNER TO postgres;

--
-- Name: g19_web_admin_duty_push_result(integer, date); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_duty_push_result(p_room integer, p_starts_on date) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  perform g19_private.require_web_admin();
  return g19_private.manual_duty_result((select request_id from g19_private.manual_duty_push
    where room = p_room and starts_on = p_starts_on order by created_at desc limit 1));
end;
$$;


ALTER FUNCTION public.g19_web_admin_duty_push_result(p_room integer, p_starts_on date) OWNER TO postgres;

--
-- Name: g19_web_admin_history(integer, timestamp with time zone, text); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_history(p_room integer, p_before_time timestamp with time zone DEFAULT NULL::timestamp with time zone, p_before_key text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  perform g19_private.require_web_admin();
  return (
    with events as (
      select 'connected:' || id key, created_at at_time,
        case when browser_known then 'reconnected' when browser_known = false then 'connected' else 'connected_legacy' end kind, id device_id
      from g19_private.devices where room = p_room
      union all
      select 'revoked:' || id, revoked_at,
        case revoke_reason when 'admin' then 'admin_detached' when 'resident' then 'self_detached' else 'detached_legacy' end, id
      from g19_private.devices where room = p_room and revoked_at is not null
      union all
      select 'release:' || id, performed_at, 'room_released', null::uuid
      from g19_private.room_reset_audit where room = p_room and action = 'release_room'
      union all
      select 'blocked:' || id, occurred_at, 'blocked', device_id
      from g19_private.blocked_attempts where room = p_room
    ), page as (
      select * from events
      where p_before_time is null or (at_time, key) < (p_before_time, p_before_key)
      order by at_time desc, key desc limit 26
    )
    select jsonb_build_object('more', count(*) > 25, 'events', coalesce((
      select jsonb_agg(jsonb_build_object('key', key, 'at', at_time, 'kind', kind, 'deviceId', device_id)
        order by at_time desc, key desc) from (select * from page limit 25) items
    ), '[]'::jsonb)) from page
  );
end;
$$;


ALTER FUNCTION public.g19_web_admin_history(p_room integer, p_before_time timestamp with time zone, p_before_key text) OWNER TO postgres;

--
-- Name: g19_web_admin_release(integer, integer, uuid[]); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_release(p_room integer, p_generation integer, p_devices uuid[]) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  actor uuid := g19_private.require_web_admin();
  room_generation integer;
  current_devices uuid[];
  revoked integer;
begin
  select generation into room_generation from g19_private.rooms where room = p_room and occupied for update;
  if not found or room_generation is distinct from p_generation then
    raise sqlstate 'PT409' using message = 'room_changed';
  end if;
  select array(select id from g19_private.devices
      where room = p_room and generation = room_generation and revoked_at is null order by id)
    into current_devices;
  if current_devices is distinct from array(select unnest(p_devices) order by 1) then
    raise sqlstate 'PT409' using message = 'room_changed';
  end if;
  revoked := public.g19_admin_change_resident(p_room, p_generation, cardinality(current_devices));
  update g19_private.room_reset_audit set auth_user_id = actor
    where id = currval(pg_get_serial_sequence('g19_private.room_reset_audit','id'));
  return revoked;
end;
$$;


ALTER FUNCTION public.g19_web_admin_release(p_room integer, p_generation integer, p_devices uuid[]) OWNER TO postgres;

--
-- Name: g19_web_admin_rooms(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_rooms() RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  perform g19_private.require_web_admin();
  return (
    select jsonb_agg(jsonb_build_object(
      'room', r.room, 'generation', r.generation, 'occupied', r.occupied,
      'devices', coalesce((
        select jsonb_agg(jsonb_build_object('id', d.id, 'kind', coalesce(d.device_kind, 'other'),
          'connectedAt', d.created_at, 'known', d.browser_known)
          order by d.created_at, d.id)
        from g19_private.devices d
        where d.room = r.room and d.generation = r.generation and d.revoked_at is null
      ), '[]'::jsonb)
    ) order by r.room)
    from g19_private.rooms r
  );
end;
$$;


ALTER FUNCTION public.g19_web_admin_rooms() OWNER TO postgres;

--
-- Name: g19_web_admin_save_announcement(text, integer, text, jsonb, date, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_save_announcement(p_id text, p_revision integer, p_title text, p_content jsonb, p_ends_on date, p_publish boolean) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
declare
  actor uuid := g19_private.require_web_admin();
  existing g19_private.announcements;
  stamp timestamptz := statement_timestamp();
  local_now timestamp := stamp at time zone 'Europe/Warsaw';
  new_expiry timestamptz;
  plain text;
  clean_title text := btrim(p_title);
  new_id text;
begin
  if clean_title is null or length(clean_title) not between 1 and 160 or p_content is null
    or octet_length(p_content::text) > 65536 or p_publish is null then
    raise sqlstate 'PT400' using message = 'invalid_announcement';
  end if;
  perform g19_private.validate_announcement_nodes(p_content);
  plain := btrim(regexp_replace(g19_private.announcement_plain_text(p_content), '[[:space:]]+', ' ', 'g'));
  if length(plain) > 12000 or (p_publish and length(plain) = 0) then
    raise sqlstate 'PT400' using message = 'invalid_announcement_content';
  end if;
  if p_revision is not null then
    select a.* into existing from g19_private.announcements a where a.id = p_id for update;
    if not found or existing.deleted_at is not null or existing.revision is distinct from p_revision
      or (p_publish and existing.state <> 'draft') then
      raise sqlstate 'PT409' using message = 'announcement_changed';
    end if;
  end if;
  if p_revision is null and p_id is not null
    and p_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise sqlstate 'PT400' using message = 'invalid_announcement_id';
  end if;
  new_expiry := existing.expires_at;
  if existing.state = 'withdrawn' or (existing.state = 'published' and existing.expires_at <= stamp) then
    p_ends_on := existing.ends_on;
  elsif existing.state = 'published' and p_ends_on is not distinct from existing.ends_on then
    null;
  elsif p_ends_on is not null then
    if not isfinite(p_ends_on) or p_ends_on > local_now::date + 3650
      or p_ends_on < local_now::date then
      raise sqlstate 'PT400' using message = 'invalid_announcement_expiry';
    end if;
    if p_publish or existing.state = 'published' then
      new_expiry := ((p_ends_on + 1)::timestamp at time zone 'Europe/Warsaw');
    end if;
  elsif p_publish then
    new_expiry := g19_private.announcement_default_expiry(stamp);
  elsif existing.state = 'published' then
    p_ends_on := existing.ends_on;
  end if;
  if p_revision is null then
    insert into g19_private.announcements (id, title, content, state, published_at, expires_at, ends_on,
      changed_by, push_title, push_body)
    values (coalesce(p_id, gen_random_uuid()::text), clean_title, p_content,
      case when p_publish then 'published' else 'draft' end,
      case when p_publish then stamp end, new_expiry, p_ends_on, actor,
      case when p_publish then clean_title end, case when p_publish then plain end)
    on conflict (id) do nothing returning id into new_id;
    if new_id is not null then return new_id; end if;
    select a.* into existing from g19_private.announcements a where a.id = p_id;
    if existing.revision = 1 and existing.changed_by = actor and existing.title = clean_title
      and existing.content = p_content and existing.ends_on is not distinct from p_ends_on
      and existing.state = (case when p_publish then 'published' else 'draft' end) then
      return p_id;
    end if;
    raise sqlstate 'PT409' using message = 'announcement_changed';
  end if;
  update g19_private.announcements a
  set title = clean_title, content = p_content,
    state = case when p_publish then 'published' else a.state end,
    published_at = case when p_publish then stamp else a.published_at end,
    expires_at = new_expiry, ends_on = p_ends_on, changed_by = actor, updated_at = stamp,
    revision = a.revision + 1,
    content_version = a.content_version + case when a.title is distinct from clean_title
      or a.content is distinct from p_content then 1 else 0 end,
    legacy_hide_key = case when a.title is not distinct from clean_title
      and a.content is not distinct from p_content and a.expires_at is not distinct from new_expiry
      then a.legacy_hide_key end,
    push_title = case when p_publish then clean_title else a.push_title end,
    push_body = case when p_publish then plain else a.push_body end
  where a.id = p_id;
  return p_id;
end;
$_$;


ALTER FUNCTION public.g19_web_admin_save_announcement(p_id text, p_revision integer, p_title text, p_content jsonb, p_ends_on date, p_publish boolean) OWNER TO postgres;

--
-- Name: g19_web_admin_save_duty(integer, date, boolean); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_save_duty(p_room integer, p_starts_on date, p_missed boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  perform g19_private.require_web_admin();
  if not g19_private.valid_duty(p_room, p_starts_on) or p_missed is null
      or (p_missed and p_starts_on > (statement_timestamp() at time zone 'Europe/Warsaw')::date) then
    raise sqlstate 'PT400' using message = 'duty_status_invalid';
  end if;
  if p_missed then
    insert into g19_private.missed_duties (room, starts_on)
    values (p_room, p_starts_on) on conflict (room, starts_on) do nothing;
  else
    delete from g19_private.missed_duties where room = p_room and starts_on = p_starts_on;
  end if;
  return p_missed;
end;
$$;


ALTER FUNCTION public.g19_web_admin_save_duty(p_room integer, p_starts_on date, p_missed boolean) OWNER TO postgres;

--
-- Name: g19_web_admin_send_duty(integer, date, uuid); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_send_duty(p_room integer, p_starts_on date, p_request_id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  previous g19_private.manual_duty_push;
  is_missed boolean;
  notification_title text;
  notification_body text;
  period text;
begin
  perform g19_private.require_web_admin();
  if not g19_private.valid_duty(p_room, p_starts_on) or p_request_id is null then
    raise sqlstate 'PT400' using message = 'duty_push_invalid';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text, 0));
  -- Serialize confirmation for the same room and period across all admin tabs.
  perform pg_advisory_xact_lock(p_room, p_starts_on - date '2026-10-31');
  select job.* into previous
  from g19_private.manual_duty_push job
  where job.request_id = coalesce(
    (select a.job_id from g19_private.manual_duty_push_aliases a where a.request_id = p_request_id),
    p_request_id
  );
  if found then
    if (previous.room, previous.starts_on) is distinct from (p_room, p_starts_on) then
      raise sqlstate 'PT409' using message = 'duty_push_request_conflict';
    end if;
    return g19_private.manual_duty_result(previous.request_id);
  end if;
  select * into previous from g19_private.manual_duty_push
    where room = p_room and starts_on = p_starts_on order by created_at desc limit 1;
  if found and g19_private.manual_duty_result(previous.request_id)->>'status' = 'pending' then
    insert into g19_private.manual_duty_push_aliases(request_id, job_id)
      values (p_request_id, previous.request_id);
    return g19_private.manual_duty_result(previous.request_id);
  end if;

  select exists(select 1 from g19_private.missed_duties where room = p_room and starts_on = p_starts_on) into is_missed;
  period := to_char(p_starts_on, 'YYYY-MM-DD') || ' – ' || to_char(p_starts_on + 1, 'YYYY-MM-DD');
  notification_title := case when is_missed then 'Przypomnienie o niewykonanym dyżurze' else 'Przypomnienie o dyżurze' end;
  notification_body := 'Pokój nr ' || p_room || case when is_missed
    then ' — dyżur nadal wymaga wykonania (' || period || ').'
    else ' — przypomnienie o sprzątaniu (' || period || ').' end;
  insert into g19_private.manual_duty_push(request_id, room, starts_on, missed)
    values (p_request_id, p_room, p_starts_on, is_missed);
  with recipients as (
    insert into g19_private.notification_inbox(device_id, category, event_key, title, description, target, created_at)
    select d.id, 'duties', 'manual:' || p_request_id, notification_title, notification_body, '#calendar-title', clock_timestamp()
    from g19_private.devices d join g19_private.rooms r on r.room = d.room and r.generation = d.generation
    join g19_private.push_subscriptions s on s.device_id = d.id
    where d.room = p_room and d.revoked_at is null and 'duties' = any(s.categories)
    returning id
  )
  insert into g19_private.manual_duty_recipients(request_id, notification_id)
    select p_request_id, id from recipients;
  return g19_private.manual_duty_result(p_request_id);
end;
$$;


ALTER FUNCTION public.g19_web_admin_send_duty(p_room integer, p_starts_on date, p_request_id uuid) OWNER TO postgres;

--
-- Name: g19_web_admin_withdraw_announcement(text, integer); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.g19_web_admin_withdraw_announcement(p_id text, p_revision integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  actor uuid := g19_private.require_web_admin();
begin
  update g19_private.announcements a
  set state = 'withdrawn', changed_by = actor, updated_at = statement_timestamp(),
    withdrawn_at = statement_timestamp(),
    revision = a.revision + 1
  where a.id = p_id and a.revision = p_revision and a.state = 'published'
    and (a.expires_at is null or a.expires_at > statement_timestamp());
  if not found then raise sqlstate 'PT409' using message = 'announcement_changed'; end if;
end;
$$;


ALTER FUNCTION public.g19_web_admin_withdraw_announcement(p_id text, p_revision integer) OWNER TO postgres;

--
-- Name: announcements; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.announcements (
    id text DEFAULT (gen_random_uuid())::text NOT NULL,
    title text NOT NULL,
    content jsonb NOT NULL,
    state text DEFAULT 'draft'::text NOT NULL,
    created_at timestamp with time zone DEFAULT statement_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT statement_timestamp() NOT NULL,
    published_at timestamp with time zone,
    expires_at timestamp with time zone,
    ends_on date,
    withdrawn_at timestamp with time zone,
    changed_by uuid,
    content_version integer DEFAULT 1 NOT NULL,
    revision integer DEFAULT 1 NOT NULL,
    legacy_hide_key text,
    push_title text,
    push_body text,
    deleted_at timestamp with time zone,
    CONSTRAINT announcements_state_check CHECK ((state = ANY (ARRAY['draft'::text, 'published'::text, 'withdrawn'::text])))
);


ALTER TABLE g19_private.announcements OWNER TO postgres;

--
-- Name: blocked_attempts; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.blocked_attempts (
    id bigint NOT NULL,
    room smallint NOT NULL,
    generation integer NOT NULL,
    device_id uuid,
    occurred_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE g19_private.blocked_attempts OWNER TO postgres;

--
-- Name: blocked_attempts_id_seq; Type: SEQUENCE; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.blocked_attempts ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME g19_private.blocked_attempts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: blocked_browsers; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.blocked_browsers (
    room smallint NOT NULL,
    browser_hash bytea NOT NULL
);


ALTER TABLE g19_private.blocked_browsers OWNER TO postgres;

--
-- Name: chat_revision; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.chat_revision (
    singleton boolean DEFAULT true NOT NULL,
    version bigint DEFAULT 0 NOT NULL,
    CONSTRAINT chat_revision_singleton_check CHECK (singleton)
);


ALTER TABLE g19_private.chat_revision OWNER TO postgres;

--
-- Name: manual_duty_push; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.manual_duty_push (
    request_id uuid NOT NULL,
    room smallint NOT NULL,
    starts_on date NOT NULL,
    missed boolean NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT manual_duty_push_room_check CHECK (((room >= 1) AND (room <= 4)))
);


ALTER TABLE g19_private.manual_duty_push OWNER TO postgres;

--
-- Name: manual_duty_push_aliases; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.manual_duty_push_aliases (
    request_id uuid NOT NULL,
    job_id uuid NOT NULL
);


ALTER TABLE g19_private.manual_duty_push_aliases OWNER TO postgres;

--
-- Name: manual_duty_recipients; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.manual_duty_recipients (
    request_id uuid NOT NULL,
    notification_id bigint NOT NULL,
    outcome text,
    CONSTRAINT manual_duty_recipients_outcome_check CHECK ((outcome = ANY (ARRAY['sent'::text, 'failed'::text, 'gone'::text])))
);


ALTER TABLE g19_private.manual_duty_recipients OWNER TO postgres;

--
-- Name: messages; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.messages (
    id bigint NOT NULL,
    device_id uuid NOT NULL,
    request_id uuid NOT NULL,
    body text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    reply_to bigint,
    sender_period uuid,
    CONSTRAINT messages_body_check CHECK (((char_length(body) >= 1) AND (char_length(body) <= 1500)))
);


ALTER TABLE g19_private.messages OWNER TO postgres;

--
-- Name: messages_id_seq; Type: SEQUENCE; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.messages ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME g19_private.messages_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: missed_duties; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.missed_duties (
    room smallint NOT NULL,
    starts_on date NOT NULL,
    CONSTRAINT missed_duties_room_check CHECK (((room >= 1) AND (room <= 4)))
);


ALTER TABLE g19_private.missed_duties OWNER TO postgres;

--
-- Name: notification_inbox; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.notification_inbox (
    id bigint NOT NULL,
    device_id uuid NOT NULL,
    category text NOT NULL,
    event_key text NOT NULL,
    title text NOT NULL,
    description text NOT NULL,
    target text NOT NULL,
    created_at timestamp with time zone NOT NULL,
    read_at timestamp with time zone,
    received_at timestamp with time zone DEFAULT statement_timestamp() NOT NULL,
    presented_at timestamp with time zone,
    announcement_push_summary text,
    private_conversation_id uuid,
    private_message_id uuid,
    CONSTRAINT notification_inbox_category_check CHECK ((category = ANY (ARRAY['messages'::text, 'announcements'::text, 'duties'::text]))),
    CONSTRAINT private_notification_shape CHECK ((((private_conversation_id IS NULL) AND (private_message_id IS NULL)) OR ((private_conversation_id IS NOT NULL) AND (private_message_id IS NOT NULL) AND (category = 'messages'::text) AND (event_key = ('private:'::text || (private_message_id)::text)) AND (target = ('#dyskusje/prywatne/'::text || (private_conversation_id)::text)) AND (title = 'Nowa wiadomość prywatna'::text) AND (description ~ '^Pokój nr [1-4]$'::text))))
);


ALTER TABLE g19_private.notification_inbox OWNER TO postgres;

--
-- Name: notification_inbox_id_seq; Type: SEQUENCE; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.notification_inbox ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME g19_private.notification_inbox_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: notification_preferences; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.notification_preferences (
    room smallint NOT NULL,
    generation integer NOT NULL,
    categories text[] NOT NULL
);


ALTER TABLE g19_private.notification_preferences OWNER TO postgres;

--
-- Name: notification_presence; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.notification_presence (
    device_id uuid NOT NULL,
    tab uuid NOT NULL,
    active_since timestamp with time zone NOT NULL,
    active_until timestamp with time zone NOT NULL
);


ALTER TABLE g19_private.notification_presence OWNER TO postgres;

--
-- Name: pair_attempts; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.pair_attempts (
    room smallint NOT NULL,
    generation integer NOT NULL,
    window_start timestamp with time zone NOT NULL,
    attempts integer NOT NULL
);


ALTER TABLE g19_private.pair_attempts OWNER TO postgres;

--
-- Name: pairings; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.pairings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    room smallint NOT NULL,
    generation integer NOT NULL,
    claim_hash bytea NOT NULL,
    claim_nonce uuid DEFAULT gen_random_uuid() NOT NULL,
    device_id uuid,
    state text DEFAULT 'pending'::text NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    expires_at timestamp with time zone DEFAULT (clock_timestamp() + '00:02:00'::interval) NOT NULL,
    numeric_code text,
    browser_hash bytea,
    CONSTRAINT pairings_numeric_code_check CHECK ((numeric_code ~ '^[0-9]{6}$'::text)),
    CONSTRAINT pairings_state_check CHECK ((state = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text, 'claimed'::text, 'cancelled'::text])))
);


ALTER TABLE g19_private.pairings OWNER TO postgres;

--
-- Name: private_chat_settings; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_chat_settings (
    singleton boolean DEFAULT true NOT NULL,
    enabled boolean DEFAULT false NOT NULL,
    CONSTRAINT private_chat_settings_singleton_check CHECK (singleton)
);


ALTER TABLE g19_private.private_chat_settings OWNER TO postgres;

--
-- Name: private_current_period; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_current_period (
    room smallint NOT NULL,
    period_id uuid NOT NULL
);


ALTER TABLE g19_private.private_current_period OWNER TO postgres;

--
-- Name: private_members; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_members (
    conversation_id uuid NOT NULL,
    room smallint NOT NULL,
    period_id uuid NOT NULL
);


ALTER TABLE g19_private.private_members OWNER TO postgres;

--
-- Name: private_messages; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    conversation_id uuid NOT NULL,
    seq bigint NOT NULL,
    device_id uuid NOT NULL,
    sender_room smallint NOT NULL,
    sender_period uuid NOT NULL,
    request_id uuid NOT NULL,
    body text NOT NULL,
    reply_to uuid,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT private_messages_body_check CHECK (((char_length(body) >= 1) AND (char_length(body) <= 1500))),
    CONSTRAINT private_messages_check CHECK (((reply_to IS NULL) OR (reply_to <> id))),
    CONSTRAINT private_messages_seq_check CHECK ((seq > 0))
);


ALTER TABLE g19_private.private_messages OWNER TO postgres;

--
-- Name: private_periods; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_periods (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    room smallint NOT NULL,
    started_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    ended_at timestamp with time zone,
    CONSTRAINT private_periods_check CHECK (((ended_at IS NULL) OR (ended_at >= started_at)))
);


ALTER TABLE g19_private.private_periods OWNER TO postgres;

--
-- Name: private_presence; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_presence (
    device_id uuid NOT NULL,
    tab uuid NOT NULL,
    conversation_id uuid NOT NULL,
    active_since timestamp with time zone NOT NULL,
    active_until timestamp with time zone NOT NULL,
    CONSTRAINT private_presence_check CHECK ((active_until >= active_since))
);


ALTER TABLE g19_private.private_presence OWNER TO postgres;

--
-- Name: private_read_cursors; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.private_read_cursors (
    conversation_id uuid NOT NULL,
    room smallint NOT NULL,
    period_id uuid NOT NULL,
    last_read_seq bigint,
    read_at timestamp with time zone
);


ALTER TABLE g19_private.private_read_cursors OWNER TO postgres;

--
-- Name: push_delivery; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.push_delivery (
    notification_id bigint NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    next_attempt_at timestamp with time zone DEFAULT now() NOT NULL,
    lease uuid,
    endpoint text NOT NULL,
    finished boolean DEFAULT false NOT NULL
);


ALTER TABLE g19_private.push_delivery OWNER TO postgres;

--
-- Name: push_subscriptions; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.push_subscriptions (
    device_id uuid NOT NULL,
    endpoint text NOT NULL,
    p256dh text NOT NULL,
    auth text NOT NULL,
    categories text[] NOT NULL,
    enabled_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


ALTER TABLE g19_private.push_subscriptions OWNER TO postgres;

--
-- Name: reactions; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.reactions (
    message_id bigint NOT NULL,
    room smallint NOT NULL,
    generation integer NOT NULL,
    vote smallint NOT NULL,
    CONSTRAINT reactions_vote_check CHECK ((vote = ANY (ARRAY['-1'::integer, 1])))
);


ALTER TABLE g19_private.reactions OWNER TO postgres;

--
-- Name: room_reset_audit; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.room_reset_audit (
    id bigint NOT NULL,
    room smallint NOT NULL,
    generation integer NOT NULL,
    performed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    administrator name DEFAULT SESSION_USER NOT NULL,
    result text NOT NULL,
    devices_revoked integer NOT NULL,
    action text DEFAULT 'release_room'::text NOT NULL,
    auth_user_id uuid,
    CONSTRAINT room_reset_audit_action_check CHECK ((action = ANY (ARRAY['release_room'::text, 'detach_device'::text]))),
    CONSTRAINT room_reset_audit_result_check CHECK ((result = 'revoked'::text))
);


ALTER TABLE g19_private.room_reset_audit OWNER TO postgres;

--
-- Name: room_reset_audit_id_seq; Type: SEQUENCE; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.room_reset_audit ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME g19_private.room_reset_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: rooms; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.rooms (
    room smallint NOT NULL,
    generation integer DEFAULT 1 NOT NULL,
    occupied boolean DEFAULT false NOT NULL,
    CONSTRAINT rooms_room_check CHECK (((room >= 1) AND (room <= 4)))
);


ALTER TABLE g19_private.rooms OWNER TO postgres;

--
-- Name: web_admin; Type: TABLE; Schema: g19_private; Owner: postgres
--

CREATE TABLE g19_private.web_admin (
    singleton boolean DEFAULT true NOT NULL,
    user_id uuid NOT NULL,
    CONSTRAINT web_admin_singleton_check CHECK (singleton)
);


ALTER TABLE g19_private.web_admin OWNER TO postgres;

--
-- Name: announcements announcements_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.announcements
    ADD CONSTRAINT announcements_pkey PRIMARY KEY (id);


--
-- Name: blocked_attempts blocked_attempts_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.blocked_attempts
    ADD CONSTRAINT blocked_attempts_pkey PRIMARY KEY (id);


--
-- Name: blocked_browsers blocked_browsers_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.blocked_browsers
    ADD CONSTRAINT blocked_browsers_pkey PRIMARY KEY (room, browser_hash);


--
-- Name: chat_revision chat_revision_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.chat_revision
    ADD CONSTRAINT chat_revision_pkey PRIMARY KEY (singleton);


--
-- Name: devices devices_enrollment_hash_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.devices
    ADD CONSTRAINT devices_enrollment_hash_key UNIQUE (enrollment_hash);


--
-- Name: devices devices_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.devices
    ADD CONSTRAINT devices_pkey PRIMARY KEY (id);


--
-- Name: devices devices_token_hash_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.devices
    ADD CONSTRAINT devices_token_hash_key UNIQUE (token_hash);


--
-- Name: manual_duty_push_aliases manual_duty_push_aliases_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.manual_duty_push_aliases
    ADD CONSTRAINT manual_duty_push_aliases_pkey PRIMARY KEY (request_id);


--
-- Name: manual_duty_push manual_duty_push_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.manual_duty_push
    ADD CONSTRAINT manual_duty_push_pkey PRIMARY KEY (request_id);


--
-- Name: manual_duty_recipients manual_duty_recipients_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.manual_duty_recipients
    ADD CONSTRAINT manual_duty_recipients_pkey PRIMARY KEY (notification_id);


--
-- Name: messages messages_device_id_request_id_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.messages
    ADD CONSTRAINT messages_device_id_request_id_key UNIQUE (device_id, request_id);


--
-- Name: messages messages_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.messages
    ADD CONSTRAINT messages_pkey PRIMARY KEY (id);


--
-- Name: missed_duties missed_duties_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.missed_duties
    ADD CONSTRAINT missed_duties_pkey PRIMARY KEY (room, starts_on);


--
-- Name: notification_inbox notification_inbox_device_id_category_event_key_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_inbox
    ADD CONSTRAINT notification_inbox_device_id_category_event_key_key UNIQUE (device_id, category, event_key);


--
-- Name: notification_inbox notification_inbox_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_inbox
    ADD CONSTRAINT notification_inbox_pkey PRIMARY KEY (id);


--
-- Name: notification_preferences notification_preferences_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_preferences
    ADD CONSTRAINT notification_preferences_pkey PRIMARY KEY (room, generation);


--
-- Name: notification_presence notification_presence_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_presence
    ADD CONSTRAINT notification_presence_pkey PRIMARY KEY (device_id, tab);


--
-- Name: pair_attempts pair_attempts_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.pair_attempts
    ADD CONSTRAINT pair_attempts_pkey PRIMARY KEY (room);


--
-- Name: pairings pairings_claim_hash_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.pairings
    ADD CONSTRAINT pairings_claim_hash_key UNIQUE (claim_hash);


--
-- Name: pairings pairings_numeric_code_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.pairings
    ADD CONSTRAINT pairings_numeric_code_key UNIQUE (numeric_code);


--
-- Name: pairings pairings_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.pairings
    ADD CONSTRAINT pairings_pkey PRIMARY KEY (id);


--
-- Name: private_chat_settings private_chat_settings_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_chat_settings
    ADD CONSTRAINT private_chat_settings_pkey PRIMARY KEY (singleton);


--
-- Name: private_conversations private_conversations_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_conversations
    ADD CONSTRAINT private_conversations_pkey PRIMARY KEY (id);


--
-- Name: private_conversations private_conversations_room_low_period_low_room_high_period__key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_conversations
    ADD CONSTRAINT private_conversations_room_low_period_low_room_high_period__key UNIQUE (room_low, period_low, room_high, period_high);


--
-- Name: private_current_period private_current_period_period_id_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_current_period
    ADD CONSTRAINT private_current_period_period_id_key UNIQUE (period_id);


--
-- Name: private_current_period private_current_period_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_current_period
    ADD CONSTRAINT private_current_period_pkey PRIMARY KEY (room);


--
-- Name: private_members private_members_conversation_id_room_period_id_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_members
    ADD CONSTRAINT private_members_conversation_id_room_period_id_key UNIQUE (conversation_id, room, period_id);


--
-- Name: private_members private_members_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_members
    ADD CONSTRAINT private_members_pkey PRIMARY KEY (conversation_id, room);


--
-- Name: private_messages private_messages_conversation_id_id_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_conversation_id_id_key UNIQUE (conversation_id, id);


--
-- Name: private_messages private_messages_conversation_id_seq_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_conversation_id_seq_key UNIQUE (conversation_id, seq);


--
-- Name: private_messages private_messages_device_id_request_id_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_device_id_request_id_key UNIQUE (device_id, request_id);


--
-- Name: private_messages private_messages_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_pkey PRIMARY KEY (id);


--
-- Name: private_periods private_periods_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_periods
    ADD CONSTRAINT private_periods_pkey PRIMARY KEY (id);


--
-- Name: private_periods private_periods_room_id_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_periods
    ADD CONSTRAINT private_periods_room_id_key UNIQUE (room, id);


--
-- Name: private_presence private_presence_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_presence
    ADD CONSTRAINT private_presence_pkey PRIMARY KEY (device_id, tab);


--
-- Name: private_read_cursors private_read_cursors_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_read_cursors
    ADD CONSTRAINT private_read_cursors_pkey PRIMARY KEY (conversation_id, room, period_id);


--
-- Name: push_delivery push_delivery_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.push_delivery
    ADD CONSTRAINT push_delivery_pkey PRIMARY KEY (notification_id);


--
-- Name: push_subscriptions push_subscriptions_endpoint_key; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.push_subscriptions
    ADD CONSTRAINT push_subscriptions_endpoint_key UNIQUE (endpoint);


--
-- Name: push_subscriptions push_subscriptions_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.push_subscriptions
    ADD CONSTRAINT push_subscriptions_pkey PRIMARY KEY (device_id);


--
-- Name: reactions reactions_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.reactions
    ADD CONSTRAINT reactions_pkey PRIMARY KEY (message_id, room, generation);


--
-- Name: room_reset_audit room_reset_audit_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.room_reset_audit
    ADD CONSTRAINT room_reset_audit_pkey PRIMARY KEY (id);


--
-- Name: rooms rooms_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.rooms
    ADD CONSTRAINT rooms_pkey PRIMARY KEY (room);


--
-- Name: web_admin web_admin_pkey; Type: CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.web_admin
    ADD CONSTRAINT web_admin_pkey PRIMARY KEY (singleton);


--
-- Name: devices_by_room; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX devices_by_room ON g19_private.devices USING btree (room, created_at DESC);


--
-- Name: g19_blocked_attempt_history; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX g19_blocked_attempt_history ON g19_private.blocked_attempts USING btree (room, occurred_at DESC);


--
-- Name: g19_device_browser_history; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX g19_device_browser_history ON g19_private.devices USING btree (browser_hash) WHERE (browser_hash IS NOT NULL);


--
-- Name: manual_duty_push_period; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX manual_duty_push_period ON g19_private.manual_duty_push USING btree (room, starts_on, created_at DESC);


--
-- Name: manual_duty_recipients_request; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX manual_duty_recipients_request ON g19_private.manual_duty_recipients USING btree (request_id);


--
-- Name: messages_reply_to; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX messages_reply_to ON g19_private.messages USING btree (reply_to) WHERE (reply_to IS NOT NULL);


--
-- Name: notification_recent; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX notification_recent ON g19_private.notification_inbox USING btree (device_id, created_at DESC, id DESC);


--
-- Name: pairings_by_room; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX pairings_by_room ON g19_private.pairings USING btree (room, created_at DESC);


--
-- Name: private_members_by_period; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX private_members_by_period ON g19_private.private_members USING btree (room, period_id, conversation_id);


--
-- Name: private_notification_lookup; Type: INDEX; Schema: g19_private; Owner: postgres
--

CREATE INDEX private_notification_lookup ON g19_private.notification_inbox USING btree (private_conversation_id, device_id) WHERE (private_conversation_id IS NOT NULL);


--
-- Name: devices g19_classify_browser; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_classify_browser BEFORE INSERT ON g19_private.devices FOR EACH ROW EXECUTE FUNCTION g19_private.classify_browser();


--
-- Name: devices g19_drop_private_presence; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_drop_private_presence AFTER UPDATE OF revoked_at ON g19_private.devices FOR EACH ROW WHEN (((old.revoked_at IS NULL) AND (new.revoked_at IS NOT NULL))) EXECUTE FUNCTION g19_private.drop_private_presence_revoked();


--
-- Name: devices g19_drop_revoked_subscription; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_drop_revoked_subscription AFTER UPDATE OF revoked_at ON g19_private.devices FOR EACH ROW WHEN (((old.revoked_at IS NULL) AND (new.revoked_at IS NOT NULL))) EXECUTE FUNCTION g19_private.drop_revoked_subscription();


--
-- Name: messages g19_notify_message; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_notify_message AFTER INSERT ON g19_private.messages FOR EACH ROW EXECUTE FUNCTION g19_private.notify_message();


--
-- Name: private_messages g19_notify_private_message; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_notify_private_message AFTER INSERT ON g19_private.private_messages FOR EACH ROW EXECUTE FUNCTION g19_private.notify_private_message();


--
-- Name: rooms g19_rotate_private_period; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_rotate_private_period BEFORE UPDATE OF occupied, generation ON g19_private.rooms FOR EACH ROW EXECUTE FUNCTION g19_private.rotate_private_period();


--
-- Name: private_conversations g19_seed_private_members; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_seed_private_members AFTER INSERT ON g19_private.private_conversations FOR EACH ROW EXECUTE FUNCTION g19_private.seed_private_members();


--
-- Name: private_messages g19_validate_private_message; Type: TRIGGER; Schema: g19_private; Owner: postgres
--

CREATE TRIGGER g19_validate_private_message BEFORE INSERT ON g19_private.private_messages FOR EACH ROW EXECUTE FUNCTION g19_private.validate_private_message();


--
-- Name: blocked_attempts blocked_attempts_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.blocked_attempts
    ADD CONSTRAINT blocked_attempts_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: blocked_attempts blocked_attempts_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.blocked_attempts
    ADD CONSTRAINT blocked_attempts_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: blocked_browsers blocked_browsers_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.blocked_browsers
    ADD CONSTRAINT blocked_browsers_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: devices devices_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.devices
    ADD CONSTRAINT devices_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: manual_duty_push_aliases manual_duty_push_aliases_job_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.manual_duty_push_aliases
    ADD CONSTRAINT manual_duty_push_aliases_job_id_fkey FOREIGN KEY (job_id) REFERENCES g19_private.manual_duty_push(request_id);


--
-- Name: manual_duty_recipients manual_duty_recipients_notification_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.manual_duty_recipients
    ADD CONSTRAINT manual_duty_recipients_notification_id_fkey FOREIGN KEY (notification_id) REFERENCES g19_private.notification_inbox(id) ON DELETE CASCADE;


--
-- Name: manual_duty_recipients manual_duty_recipients_request_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.manual_duty_recipients
    ADD CONSTRAINT manual_duty_recipients_request_id_fkey FOREIGN KEY (request_id) REFERENCES g19_private.manual_duty_push(request_id);


--
-- Name: messages messages_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.messages
    ADD CONSTRAINT messages_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: messages messages_reply_to_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.messages
    ADD CONSTRAINT messages_reply_to_fkey FOREIGN KEY (reply_to) REFERENCES g19_private.messages(id);


--
-- Name: messages messages_sender_period_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.messages
    ADD CONSTRAINT messages_sender_period_fkey FOREIGN KEY (sender_period) REFERENCES g19_private.private_periods(id);


--
-- Name: notification_inbox notification_inbox_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_inbox
    ADD CONSTRAINT notification_inbox_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: notification_preferences notification_preferences_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_preferences
    ADD CONSTRAINT notification_preferences_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: notification_presence notification_presence_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_presence
    ADD CONSTRAINT notification_presence_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: pair_attempts pair_attempts_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.pair_attempts
    ADD CONSTRAINT pair_attempts_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: pairings pairings_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.pairings
    ADD CONSTRAINT pairings_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: pairings pairings_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.pairings
    ADD CONSTRAINT pairings_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: private_conversations private_conversations_room_high_period_high_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_conversations
    ADD CONSTRAINT private_conversations_room_high_period_high_fkey FOREIGN KEY (room_high, period_high) REFERENCES g19_private.private_periods(room, id);


--
-- Name: private_conversations private_conversations_room_low_period_low_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_conversations
    ADD CONSTRAINT private_conversations_room_low_period_low_fkey FOREIGN KEY (room_low, period_low) REFERENCES g19_private.private_periods(room, id);


--
-- Name: private_current_period private_current_period_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_current_period
    ADD CONSTRAINT private_current_period_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: private_current_period private_current_period_room_period_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_current_period
    ADD CONSTRAINT private_current_period_room_period_id_fkey FOREIGN KEY (room, period_id) REFERENCES g19_private.private_periods(room, id);


--
-- Name: private_members private_members_conversation_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_members
    ADD CONSTRAINT private_members_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES g19_private.private_conversations(id);


--
-- Name: private_members private_members_room_period_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_members
    ADD CONSTRAINT private_members_room_period_id_fkey FOREIGN KEY (room, period_id) REFERENCES g19_private.private_periods(room, id);


--
-- Name: private_messages private_messages_conversation_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES g19_private.private_conversations(id);


--
-- Name: private_messages private_messages_conversation_id_reply_to_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_conversation_id_reply_to_fkey FOREIGN KEY (conversation_id, reply_to) REFERENCES g19_private.private_messages(conversation_id, id);


--
-- Name: private_messages private_messages_conversation_id_sender_room_sender_period_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_conversation_id_sender_room_sender_period_fkey FOREIGN KEY (conversation_id, sender_room, sender_period) REFERENCES g19_private.private_members(conversation_id, room, period_id);


--
-- Name: private_messages private_messages_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_messages
    ADD CONSTRAINT private_messages_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: notification_inbox private_notification_message; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.notification_inbox
    ADD CONSTRAINT private_notification_message FOREIGN KEY (private_conversation_id, private_message_id) REFERENCES g19_private.private_messages(conversation_id, id);


--
-- Name: private_periods private_periods_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_periods
    ADD CONSTRAINT private_periods_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: private_presence private_presence_conversation_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_presence
    ADD CONSTRAINT private_presence_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES g19_private.private_conversations(id);


--
-- Name: private_presence private_presence_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_presence
    ADD CONSTRAINT private_presence_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: private_read_cursors private_read_cursors_conversation_id_last_read_seq_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_read_cursors
    ADD CONSTRAINT private_read_cursors_conversation_id_last_read_seq_fkey FOREIGN KEY (conversation_id, last_read_seq) REFERENCES g19_private.private_messages(conversation_id, seq);


--
-- Name: private_read_cursors private_read_cursors_conversation_id_room_period_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.private_read_cursors
    ADD CONSTRAINT private_read_cursors_conversation_id_room_period_id_fkey FOREIGN KEY (conversation_id, room, period_id) REFERENCES g19_private.private_members(conversation_id, room, period_id);


--
-- Name: push_delivery push_delivery_notification_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.push_delivery
    ADD CONSTRAINT push_delivery_notification_id_fkey FOREIGN KEY (notification_id) REFERENCES g19_private.notification_inbox(id);


--
-- Name: push_subscriptions push_subscriptions_device_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.push_subscriptions
    ADD CONSTRAINT push_subscriptions_device_id_fkey FOREIGN KEY (device_id) REFERENCES g19_private.devices(id);


--
-- Name: reactions reactions_message_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.reactions
    ADD CONSTRAINT reactions_message_id_fkey FOREIGN KEY (message_id) REFERENCES g19_private.messages(id);


--
-- Name: reactions reactions_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.reactions
    ADD CONSTRAINT reactions_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: room_reset_audit room_reset_audit_room_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.room_reset_audit
    ADD CONSTRAINT room_reset_audit_room_fkey FOREIGN KEY (room) REFERENCES g19_private.rooms(room);


--
-- Name: web_admin web_admin_user_id_fkey; Type: FK CONSTRAINT; Schema: g19_private; Owner: postgres
--

ALTER TABLE ONLY g19_private.web_admin
    ADD CONSTRAINT web_admin_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id);


--
-- Name: announcements; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.announcements ENABLE ROW LEVEL SECURITY;

--
-- Name: blocked_attempts; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.blocked_attempts ENABLE ROW LEVEL SECURITY;

--
-- Name: blocked_browsers; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.blocked_browsers ENABLE ROW LEVEL SECURITY;

--
-- Name: chat_revision; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.chat_revision ENABLE ROW LEVEL SECURITY;

--
-- Name: devices; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.devices ENABLE ROW LEVEL SECURITY;

--
-- Name: manual_duty_push; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.manual_duty_push ENABLE ROW LEVEL SECURITY;

--
-- Name: manual_duty_push_aliases; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.manual_duty_push_aliases ENABLE ROW LEVEL SECURITY;

--
-- Name: manual_duty_recipients; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.manual_duty_recipients ENABLE ROW LEVEL SECURITY;

--
-- Name: messages; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.messages ENABLE ROW LEVEL SECURITY;

--
-- Name: missed_duties; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.missed_duties ENABLE ROW LEVEL SECURITY;

--
-- Name: notification_inbox; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.notification_inbox ENABLE ROW LEVEL SECURITY;

--
-- Name: notification_preferences; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.notification_preferences ENABLE ROW LEVEL SECURITY;

--
-- Name: notification_presence; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.notification_presence ENABLE ROW LEVEL SECURITY;

--
-- Name: pair_attempts; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.pair_attempts ENABLE ROW LEVEL SECURITY;

--
-- Name: pairings; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.pairings ENABLE ROW LEVEL SECURITY;

--
-- Name: private_chat_settings; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_chat_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: private_conversations; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_conversations ENABLE ROW LEVEL SECURITY;

--
-- Name: private_current_period; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_current_period ENABLE ROW LEVEL SECURITY;

--
-- Name: private_members; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_members ENABLE ROW LEVEL SECURITY;

--
-- Name: private_messages; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_messages ENABLE ROW LEVEL SECURITY;

--
-- Name: private_periods; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_periods ENABLE ROW LEVEL SECURITY;

--
-- Name: private_presence; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_presence ENABLE ROW LEVEL SECURITY;

--
-- Name: private_read_cursors; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.private_read_cursors ENABLE ROW LEVEL SECURITY;

--
-- Name: push_delivery; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.push_delivery ENABLE ROW LEVEL SECURITY;

--
-- Name: push_subscriptions; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.push_subscriptions ENABLE ROW LEVEL SECURITY;

--
-- Name: reactions; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.reactions ENABLE ROW LEVEL SECURITY;

--
-- Name: room_reset_audit; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.room_reset_audit ENABLE ROW LEVEL SECURITY;

--
-- Name: rooms; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.rooms ENABLE ROW LEVEL SECURITY;

--
-- Name: web_admin; Type: ROW SECURITY; Schema: g19_private; Owner: postgres
--

ALTER TABLE g19_private.web_admin ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

GRANT USAGE ON SCHEMA public TO g19_room_admin;


--
-- Name: FUNCTION active_devices(p_room smallint, p_generation integer); Type: ACL; Schema: g19_private; Owner: postgres
--

-- Neutralize hosted default API grants before restoring exact application ACL.
REVOKE ALL ON FUNCTION g19_private.active_devices(p_room smallint, p_generation integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.announcement_default_expiry(p_published_at timestamp with time zone) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.announcement_is_active(p_id text, p_for_push boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.announcement_plain_text(p_nodes jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.classify_browser() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.clean_message(p_body text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.drop_private_presence_revoked() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.drop_revoked_subscription() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.duty_reminder(p_now timestamp with time zone) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.inbox_snapshot(p_token text, p_categories text[], p_private boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.lock_device(p_token text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.lock_device_room(p_token text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.manual_duty_result(p_request_id uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.mark_private_read(p_actor g19_private.devices, p_conversation uuid, p_seen bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.notification_enabled(p_room smallint, p_generation integer, p_category text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.notify_message() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.notify_private_message() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.private_readable(p_device uuid, p_conversation uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.private_unread(p_room smallint, p_period uuid, p_conversation uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.private_writable(p_conversation uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.record_blocked_attempt(p_room smallint, p_generation integer, p_hash bytea) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.release_empty_room(p_room smallint, p_generation integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.require_private_conversation(p_token text, p_conversation uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.require_private_enabled() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.require_web_admin() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.require_writable_private_conversation(p_token text, p_conversation uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.rotate_private_period() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.seed_private_members() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.token_hash(p_token text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.valid_duty(p_room integer, p_starts_on date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.validate_announcement_nodes(p_nodes jsonb, p_depth integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION g19_private.validate_private_message() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_admin_change_resident(p_room integer, p_generation integer, p_active_devices integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_admin_rooms() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_announcement_delivery_active(p_id bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_bind(p_room integer, p_proof text, p_browser text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_chat_capabilities() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_chat_navigation_count(p_token text, p_seen bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_db_notification_tick(p_duty_enabled boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_general_message(p_token text, p_message bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_legacy_read(p_token text, p_before bigint, p_version bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_legacy_send(p_token text, p_request uuid, p_body text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_manual_duty_delivery_active(p_notification bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_missed_duties() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_my_devices(p_token text, p_kind text, p_browser text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notification_activity(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notification_activity_v2(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notification_preferences(p_token text, p_categories text[], p_initialize boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notification_read(p_token text, p_id bigint, p_categories text[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notification_read_v2(p_token text, p_id bigint, p_categories text[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notification_tick(p_announcements jsonb, p_duty_enabled boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notifications(p_token text, p_categories text[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_notifications_v2(p_token text, p_categories text[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_pair_cancel(p_secret text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_pair_claim(p_secret text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_pair_decide(p_token text, p_code text, p_approve boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_pair_start(p_room integer, p_browser text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_private_activity(p_token text, p_tab uuid, p_conversation uuid, p_seen_seq bigint, p_active boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_private_archive(p_token text, p_before uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_private_delivery_active(p_notification bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_private_list(p_token text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_private_message(p_token text, p_conversation uuid, p_message uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_private_read(p_token text, p_conversation uuid, p_before_seq bigint, p_revision bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_private_send(p_token text, p_peer integer, p_expected_peer_period uuid, p_request uuid, p_body text, p_reply uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_public_announcements() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_push_finish(p_id bigint, p_lease uuid, p_outcome text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_push_status(p_token text, p_endpoint text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_push_subscription(p_token text, p_endpoint text, p_p256dh text, p_auth text, p_categories text[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_push_take() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_react(p_token text, p_message bigint, p_vote integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_read(p_token text, p_before bigint, p_version bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_revoke_device(p_token text, p_device uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_rooms() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_send(p_token text, p_request uuid, p_body text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_send_reply(p_token text, p_request uuid, p_body text, p_reply bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_announcements() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_delete_announcement(p_id text, p_revision integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_detach(p_room integer, p_generation integer, p_device uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_duty_push_request(p_request_id uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_duty_push_result(p_room integer, p_starts_on date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_history(p_room integer, p_before_time timestamp with time zone, p_before_key text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_release(p_room integer, p_generation integer, p_devices uuid[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_rooms() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_save_announcement(p_id text, p_revision integer, p_title text, p_content jsonb, p_ends_on date, p_publish boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_save_duty(p_room integer, p_starts_on date, p_missed boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_send_duty(p_room integer, p_starts_on date, p_request_id uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.g19_web_admin_withdraw_announcement(p_id text, p_revision integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON SCHEMA g19_private FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON ALL TABLES IN SCHEMA g19_private FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA g19_private FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION g19_private.active_devices(p_room smallint, p_generation integer) FROM PUBLIC;


--
-- Name: FUNCTION announcement_default_expiry(p_published_at timestamp with time zone); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.announcement_default_expiry(p_published_at timestamp with time zone) FROM PUBLIC;


--
-- Name: FUNCTION announcement_is_active(p_id text, p_for_push boolean); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.announcement_is_active(p_id text, p_for_push boolean) FROM PUBLIC;


--
-- Name: FUNCTION announcement_plain_text(p_nodes jsonb); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.announcement_plain_text(p_nodes jsonb) FROM PUBLIC;


--
-- Name: FUNCTION classify_browser(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.classify_browser() FROM PUBLIC;


--
-- Name: FUNCTION clean_message(p_body text); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.clean_message(p_body text) FROM PUBLIC;


--
-- Name: FUNCTION drop_private_presence_revoked(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.drop_private_presence_revoked() FROM PUBLIC;


--
-- Name: FUNCTION drop_revoked_subscription(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.drop_revoked_subscription() FROM PUBLIC;


--
-- Name: FUNCTION duty_reminder(p_now timestamp with time zone); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.duty_reminder(p_now timestamp with time zone) FROM PUBLIC;


--
-- Name: FUNCTION inbox_snapshot(p_token text, p_categories text[], p_private boolean); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.inbox_snapshot(p_token text, p_categories text[], p_private boolean) FROM PUBLIC;


--
-- Name: FUNCTION lock_device(p_token text); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.lock_device(p_token text) FROM PUBLIC;


--
-- Name: FUNCTION lock_device_room(p_token text); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.lock_device_room(p_token text) FROM PUBLIC;


--
-- Name: FUNCTION manual_duty_result(p_request_id uuid); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.manual_duty_result(p_request_id uuid) FROM PUBLIC;


--
-- Name: FUNCTION mark_private_read(p_actor g19_private.devices, p_conversation uuid, p_seen bigint); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.mark_private_read(p_actor g19_private.devices, p_conversation uuid, p_seen bigint) FROM PUBLIC;


--
-- Name: FUNCTION notification_enabled(p_room smallint, p_generation integer, p_category text); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.notification_enabled(p_room smallint, p_generation integer, p_category text) FROM PUBLIC;


--
-- Name: FUNCTION notify_message(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.notify_message() FROM PUBLIC;


--
-- Name: FUNCTION notify_private_message(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.notify_private_message() FROM PUBLIC;


--
-- Name: FUNCTION private_readable(p_device uuid, p_conversation uuid); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.private_readable(p_device uuid, p_conversation uuid) FROM PUBLIC;


--
-- Name: FUNCTION private_unread(p_room smallint, p_period uuid, p_conversation uuid); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.private_unread(p_room smallint, p_period uuid, p_conversation uuid) FROM PUBLIC;


--
-- Name: FUNCTION private_writable(p_conversation uuid); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.private_writable(p_conversation uuid) FROM PUBLIC;


--
-- Name: FUNCTION record_blocked_attempt(p_room smallint, p_generation integer, p_hash bytea); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.record_blocked_attempt(p_room smallint, p_generation integer, p_hash bytea) FROM PUBLIC;


--
-- Name: FUNCTION release_empty_room(p_room smallint, p_generation integer); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.release_empty_room(p_room smallint, p_generation integer) FROM PUBLIC;


--
-- Name: FUNCTION require_private_conversation(p_token text, p_conversation uuid); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.require_private_conversation(p_token text, p_conversation uuid) FROM PUBLIC;


--
-- Name: FUNCTION require_private_enabled(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.require_private_enabled() FROM PUBLIC;


--
-- Name: FUNCTION require_web_admin(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.require_web_admin() FROM PUBLIC;


--
-- Name: FUNCTION require_writable_private_conversation(p_token text, p_conversation uuid); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.require_writable_private_conversation(p_token text, p_conversation uuid) FROM PUBLIC;


--
-- Name: FUNCTION rotate_private_period(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.rotate_private_period() FROM PUBLIC;


--
-- Name: FUNCTION seed_private_members(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.seed_private_members() FROM PUBLIC;


--
-- Name: FUNCTION token_hash(p_token text); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.token_hash(p_token text) FROM PUBLIC;


--
-- Name: FUNCTION valid_duty(p_room integer, p_starts_on date); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.valid_duty(p_room integer, p_starts_on date) FROM PUBLIC;


--
-- Name: FUNCTION validate_announcement_nodes(p_nodes jsonb, p_depth integer); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.validate_announcement_nodes(p_nodes jsonb, p_depth integer) FROM PUBLIC;


--
-- Name: FUNCTION validate_private_message(); Type: ACL; Schema: g19_private; Owner: postgres
--

REVOKE ALL ON FUNCTION g19_private.validate_private_message() FROM PUBLIC;


--
-- Name: FUNCTION g19_admin_change_resident(p_room integer, p_generation integer, p_active_devices integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_admin_change_resident(p_room integer, p_generation integer, p_active_devices integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_admin_change_resident(p_room integer, p_generation integer, p_active_devices integer) TO g19_room_admin;


--
-- Name: FUNCTION g19_admin_rooms(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_admin_rooms() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_admin_rooms() TO g19_room_admin;


--
-- Name: FUNCTION g19_announcement_delivery_active(p_id bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_announcement_delivery_active(p_id bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_announcement_delivery_active(p_id bigint) TO service_role;


--
-- Name: FUNCTION g19_bind(p_room integer, p_proof text, p_browser text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_bind(p_room integer, p_proof text, p_browser text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_bind(p_room integer, p_proof text, p_browser text) TO anon;


--
-- Name: FUNCTION g19_chat_capabilities(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_chat_capabilities() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_chat_capabilities() TO anon;


--
-- Name: FUNCTION g19_chat_navigation_count(p_token text, p_seen bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_chat_navigation_count(p_token text, p_seen bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_chat_navigation_count(p_token text, p_seen bigint) TO anon;


--
-- Name: FUNCTION g19_db_notification_tick(p_duty_enabled boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_db_notification_tick(p_duty_enabled boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_db_notification_tick(p_duty_enabled boolean) TO service_role;


--
-- Name: FUNCTION g19_general_message(p_token text, p_message bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_general_message(p_token text, p_message bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_general_message(p_token text, p_message bigint) TO anon;


--
-- Name: FUNCTION g19_legacy_read(p_token text, p_before bigint, p_version bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_legacy_read(p_token text, p_before bigint, p_version bigint) FROM PUBLIC;


--
-- Name: FUNCTION g19_legacy_send(p_token text, p_request uuid, p_body text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_legacy_send(p_token text, p_request uuid, p_body text) FROM PUBLIC;


--
-- Name: FUNCTION g19_manual_duty_delivery_active(p_notification bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_manual_duty_delivery_active(p_notification bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_manual_duty_delivery_active(p_notification bigint) TO service_role;


--
-- Name: FUNCTION g19_missed_duties(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_missed_duties() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_missed_duties() TO anon;
GRANT ALL ON FUNCTION public.g19_missed_duties() TO authenticated;


--
-- Name: FUNCTION g19_my_devices(p_token text, p_kind text, p_browser text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_my_devices(p_token text, p_kind text, p_browser text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_my_devices(p_token text, p_kind text, p_browser text) TO anon;


--
-- Name: FUNCTION g19_notification_activity(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notification_activity(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notification_activity(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) TO anon;


--
-- Name: FUNCTION g19_notification_activity_v2(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notification_activity_v2(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notification_activity_v2(p_token text, p_tab uuid, p_active boolean, p_seen bigint, p_presented bigint[]) TO anon;


--
-- Name: FUNCTION g19_notification_preferences(p_token text, p_categories text[], p_initialize boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notification_preferences(p_token text, p_categories text[], p_initialize boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notification_preferences(p_token text, p_categories text[], p_initialize boolean) TO anon;


--
-- Name: FUNCTION g19_notification_read(p_token text, p_id bigint, p_categories text[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notification_read(p_token text, p_id bigint, p_categories text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notification_read(p_token text, p_id bigint, p_categories text[]) TO anon;


--
-- Name: FUNCTION g19_notification_read_v2(p_token text, p_id bigint, p_categories text[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notification_read_v2(p_token text, p_id bigint, p_categories text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notification_read_v2(p_token text, p_id bigint, p_categories text[]) TO anon;


--
-- Name: FUNCTION g19_notification_tick(p_announcements jsonb, p_duty_enabled boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notification_tick(p_announcements jsonb, p_duty_enabled boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notification_tick(p_announcements jsonb, p_duty_enabled boolean) TO service_role;


--
-- Name: FUNCTION g19_notifications(p_token text, p_categories text[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notifications(p_token text, p_categories text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notifications(p_token text, p_categories text[]) TO anon;


--
-- Name: FUNCTION g19_notifications_v2(p_token text, p_categories text[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_notifications_v2(p_token text, p_categories text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_notifications_v2(p_token text, p_categories text[]) TO anon;


--
-- Name: FUNCTION g19_pair_cancel(p_secret text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_pair_cancel(p_secret text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_pair_cancel(p_secret text) TO anon;


--
-- Name: FUNCTION g19_pair_claim(p_secret text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_pair_claim(p_secret text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_pair_claim(p_secret text) TO anon;


--
-- Name: FUNCTION g19_pair_decide(p_token text, p_code text, p_approve boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_pair_decide(p_token text, p_code text, p_approve boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_pair_decide(p_token text, p_code text, p_approve boolean) TO anon;


--
-- Name: FUNCTION g19_pair_start(p_room integer, p_browser text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_pair_start(p_room integer, p_browser text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_pair_start(p_room integer, p_browser text) TO anon;


--
-- Name: FUNCTION g19_private_activity(p_token text, p_tab uuid, p_conversation uuid, p_seen_seq bigint, p_active boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_private_activity(p_token text, p_tab uuid, p_conversation uuid, p_seen_seq bigint, p_active boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_private_activity(p_token text, p_tab uuid, p_conversation uuid, p_seen_seq bigint, p_active boolean) TO anon;


--
-- Name: FUNCTION g19_private_archive(p_token text, p_before uuid); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_private_archive(p_token text, p_before uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_private_archive(p_token text, p_before uuid) TO anon;


--
-- Name: FUNCTION g19_private_delivery_active(p_notification bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_private_delivery_active(p_notification bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_private_delivery_active(p_notification bigint) TO service_role;


--
-- Name: FUNCTION g19_private_list(p_token text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_private_list(p_token text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_private_list(p_token text) TO anon;


--
-- Name: FUNCTION g19_private_message(p_token text, p_conversation uuid, p_message uuid); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_private_message(p_token text, p_conversation uuid, p_message uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_private_message(p_token text, p_conversation uuid, p_message uuid) TO anon;


--
-- Name: FUNCTION g19_private_read(p_token text, p_conversation uuid, p_before_seq bigint, p_revision bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_private_read(p_token text, p_conversation uuid, p_before_seq bigint, p_revision bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_private_read(p_token text, p_conversation uuid, p_before_seq bigint, p_revision bigint) TO anon;


--
-- Name: FUNCTION g19_private_send(p_token text, p_peer integer, p_expected_peer_period uuid, p_request uuid, p_body text, p_reply uuid); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_private_send(p_token text, p_peer integer, p_expected_peer_period uuid, p_request uuid, p_body text, p_reply uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_private_send(p_token text, p_peer integer, p_expected_peer_period uuid, p_request uuid, p_body text, p_reply uuid) TO anon;


--
-- Name: FUNCTION g19_public_announcements(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_public_announcements() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_public_announcements() TO anon;
GRANT ALL ON FUNCTION public.g19_public_announcements() TO authenticated;


--
-- Name: FUNCTION g19_push_finish(p_id bigint, p_lease uuid, p_outcome text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_push_finish(p_id bigint, p_lease uuid, p_outcome text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_push_finish(p_id bigint, p_lease uuid, p_outcome text) TO service_role;


--
-- Name: FUNCTION g19_push_status(p_token text, p_endpoint text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_push_status(p_token text, p_endpoint text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_push_status(p_token text, p_endpoint text) TO anon;


--
-- Name: FUNCTION g19_push_subscription(p_token text, p_endpoint text, p_p256dh text, p_auth text, p_categories text[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_push_subscription(p_token text, p_endpoint text, p_p256dh text, p_auth text, p_categories text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_push_subscription(p_token text, p_endpoint text, p_p256dh text, p_auth text, p_categories text[]) TO anon;


--
-- Name: FUNCTION g19_push_take(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_push_take() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_push_take() TO service_role;


--
-- Name: FUNCTION g19_react(p_token text, p_message bigint, p_vote integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_react(p_token text, p_message bigint, p_vote integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_react(p_token text, p_message bigint, p_vote integer) TO anon;


--
-- Name: FUNCTION g19_read(p_token text, p_before bigint, p_version bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_read(p_token text, p_before bigint, p_version bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_read(p_token text, p_before bigint, p_version bigint) TO anon;


--
-- Name: FUNCTION g19_revoke_device(p_token text, p_device uuid); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_revoke_device(p_token text, p_device uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_revoke_device(p_token text, p_device uuid) TO anon;


--
-- Name: FUNCTION g19_rooms(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_rooms() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_rooms() TO anon;


--
-- Name: FUNCTION g19_send(p_token text, p_request uuid, p_body text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_send(p_token text, p_request uuid, p_body text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_send(p_token text, p_request uuid, p_body text) TO anon;


--
-- Name: FUNCTION g19_send_reply(p_token text, p_request uuid, p_body text, p_reply bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_send_reply(p_token text, p_request uuid, p_body text, p_reply bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_send_reply(p_token text, p_request uuid, p_body text, p_reply bigint) TO anon;


--
-- Name: FUNCTION g19_web_admin_announcements(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_announcements() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_announcements() TO authenticated;


--
-- Name: FUNCTION g19_web_admin_delete_announcement(p_id text, p_revision integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_delete_announcement(p_id text, p_revision integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_delete_announcement(p_id text, p_revision integer) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_detach(p_room integer, p_generation integer, p_device uuid); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_detach(p_room integer, p_generation integer, p_device uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_detach(p_room integer, p_generation integer, p_device uuid) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_duty_push_request(p_request_id uuid); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_duty_push_request(p_request_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_duty_push_request(p_request_id uuid) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_duty_push_result(p_room integer, p_starts_on date); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_duty_push_result(p_room integer, p_starts_on date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_duty_push_result(p_room integer, p_starts_on date) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_history(p_room integer, p_before_time timestamp with time zone, p_before_key text); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_history(p_room integer, p_before_time timestamp with time zone, p_before_key text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_history(p_room integer, p_before_time timestamp with time zone, p_before_key text) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_release(p_room integer, p_generation integer, p_devices uuid[]); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_release(p_room integer, p_generation integer, p_devices uuid[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_release(p_room integer, p_generation integer, p_devices uuid[]) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_rooms(); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_rooms() FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_rooms() TO authenticated;


--
-- Name: FUNCTION g19_web_admin_save_announcement(p_id text, p_revision integer, p_title text, p_content jsonb, p_ends_on date, p_publish boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_save_announcement(p_id text, p_revision integer, p_title text, p_content jsonb, p_ends_on date, p_publish boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_save_announcement(p_id text, p_revision integer, p_title text, p_content jsonb, p_ends_on date, p_publish boolean) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_save_duty(p_room integer, p_starts_on date, p_missed boolean); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_save_duty(p_room integer, p_starts_on date, p_missed boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_save_duty(p_room integer, p_starts_on date, p_missed boolean) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_send_duty(p_room integer, p_starts_on date, p_request_id uuid); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_send_duty(p_room integer, p_starts_on date, p_request_id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_send_duty(p_room integer, p_starts_on date, p_request_id uuid) TO authenticated;


--
-- Name: FUNCTION g19_web_admin_withdraw_announcement(p_id text, p_revision integer); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON FUNCTION public.g19_web_admin_withdraw_announcement(p_id text, p_revision integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.g19_web_admin_withdraw_announcement(p_id text, p_revision integer) TO authenticated;


--
-- PostgreSQL database dump complete
--
