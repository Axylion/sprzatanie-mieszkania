begin;

create or replace function public.g19_send_reply(p_token text,p_request uuid,p_body text,p_reply bigint)
returns text language plpgsql security definer set search_path='' as $$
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

create or replace function public.g19_private_send(p_token text,p_peer integer,p_expected_peer_period uuid,p_request uuid,p_body text,p_reply uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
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

commit;
