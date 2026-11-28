import {test} from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {pushPayload} from '../supabase/functions/g19-deliver/events.mjs';
import {setupPrivateDatabase as setup} from './helpers/private-database.mjs';
test('Private messages share a pair across devices, preserve general chat and synchronize scoped room cursors',async t=>{
 const {db,rpc,token,pair,send}=await setup(t);const second=await pair(token[2],2);
 const key=randomUUID();const a=await send(token[1],2,'Pierwsza prywatna',null,key);
 const expected=(await rpc('private_list',[token[1]])).items.find(x=>x.room===2).peerPeriod;
 const retry=await rpc('private_send',[token[1],2,expected,key,'Pierwsza prywatna',null]);assert.deepEqual(retry,a);
 await assert.rejects(rpc('private_send',[token[1],2,expected,key,'Inna treść',null]),{code:'PT409'});
 assert.equal((await db.query('select count(*)::int n from g19_private.private_messages')).rows[0].n,1);
 const b=await send(second,1,'Odpowiedź',a.id);
 assert.equal(a.conversation,b.conversation);
 const list=await rpc('private_list',[token[2]]);assert.equal(list.items.length,3);assert.equal(list.items.some(x=>x.room===2),false);assert.equal(list.unread,1);
 const read=await rpc('private_read',[token[2],a.conversation,null,null]);assert.equal(read.messages.length,2);assert.equal(read.messages[1].reply.id,a.id);assert.equal(read.readOnly,false);
 assert.equal((await rpc('private_list',[second])).unread,1);
 await rpc('private_activity',[token[2],randomUUID(),a.conversation,b.seq,true]);
 assert.equal((await rpc('private_list',[second])).unread,0);
 assert.equal((await rpc('notifications_v2',[second,['messages']])).unread,0);
 assert.equal((await rpc('read',[token[3],null,null])).messages.length,0);
 assert.equal((await rpc('chat_navigation_count',[token[3],'0'])).unread,0);
 assert.equal((await db.query('select version from g19_private.chat_revision where singleton')).rows[0].version,0);
 await assert.rejects(rpc('private_activity',[token[2],randomUUID(),a.conversation,9999,true]),{code:'PT400'});
});
test('Private API rejects unrelated rooms, admin privilege, forged replies, cursors and direct CRUD',async t=>{
 const {db,rpc,token,send}=await setup(t);const a=await send(token[1],2,'Tylko 1–2');const b=await send(token[2],4,'Tylko 2–4');
 await assert.rejects(rpc('private_read',[token[3],a.conversation,null,null]),{code:'PT404'});
 const user=randomUUID(),session=randomUUID();await db.query('insert into auth.users values($1)',[user]);await db.query('insert into auth.sessions(id,user_id) values($1,$2)',[session,user]);await db.query('insert into g19_private.web_admin(user_id) values($1)',[user]);
 assert.equal((await rpc('web_admin_rooms',[],'authenticated',{sub:user,session_id:session})).length,4);
 await assert.rejects(rpc('private_read',[token[1],b.conversation,null,null],'anon',{sub:user,session_id:session}),{code:'PT404'});
 await assert.rejects(rpc('private_read',[null,b.conversation,null,null],'authenticated',{sub:user,session_id:session}),{code:'42501'});
 await assert.rejects(send(token[3],2,'Чужая цитата',a.id),{code:'PT404'});
 await assert.rejects(rpc('private_message',[token[2],b.conversation,a.id]),{code:'PT404'});
 await assert.rejects(rpc('private_activity',[token[3],randomUUID(),a.conversation,1,true]),{code:'PT404'});
 const listing=await rpc('private_list',[token[3]]);assert.equal(listing.unread,0);assert.ok(listing.items.every(x=>x.lastMessage===null));
 for(const role of['anon','authenticated','service_role'])for(const sql of['select * from g19_private.private_messages','insert into g19_private.private_messages default values',"update g19_private.private_messages set body='x' where id is not null",'delete from g19_private.private_messages where id is not null']){
  await assert.rejects(db.transaction(async tx=>{await tx.exec('set local role '+role);await tx.exec(sql);}),{code:'42501'});
 }
 assert.equal((await db.query("select count(*)::int n from pg_publication_tables where tablename like 'private_%'")).rows[0].n,0);
});
test('Archive remains readable only to the surviving period, forbids sends/replies and starts a clean new conversation',async t=>{
 const {db,rpc,token,send,bind,peer,devices,pair}=await setup(t);const a=await send(token[1],2,'Старая история');await send(token[2],1,'Старый ответ',a.id);
 const oldPeer=(await peer(token[2],1)).peerPeriod;
 const generation=(await db.query('select generation from g19_private.rooms where room=1')).rows[0].generation;
 await db.query('select public.g19_admin_change_resident(1,$1,1)',[generation]);const next=await bind(1);
 await assert.rejects(rpc('private_read',[token[1],a.conversation,null,null]),{code:'PT401'});
 await assert.rejects(rpc('private_read',[next,a.conversation,null,null]),{code:'PT404'});
 const roommate=await pair(token[2],2);
 assert.equal((await rpc('private_read',[roommate,a.conversation,null,null])).readOnly,true);
 const archive=await rpc('private_archive',[token[2],null]);assert.equal(archive.items.length,1);assert.equal(archive.items[0].id,a.conversation);
 assert.equal((await rpc('private_read',[token[2],a.conversation,null,null])).readOnly,true);
 assert.equal((await rpc('private_message',[token[2],a.conversation,a.id])).focusId,a.id);
 await assert.rejects(send(token[2],1,'Нельзя в старый период',null,randomUUID(),oldPeer),{code:'PT409'});
 await assert.rejects(send(token[2],1,'Нельзя ответить старому',a.id),{code:'PT404'});
 const fresh=await send(next,2,'Новая история');assert.notEqual(fresh.conversation,a.conversation);
 assert.equal((await rpc('private_read',[next,fresh.conversation,null,null])).messages.length,1);
 assert.equal((await rpc('private_archive',[next,null])).items.length,0);
 await rpc('private_activity',[token[2],randomUUID(),a.conversation,'2',true]);
 assert.equal((await rpc('private_archive',[token[2],null])).items[0].unread,0);
 for(const d of(await devices(token[2])).filter(d=>!d.current))await rpc('revoke_device',[token[2],d.id]);
 const current=(await devices(token[2])).find(d=>d.current);await rpc('revoke_device',[token[2],current.id]);const secondNew=await bind(2);
 await assert.rejects(rpc('private_read',[secondNew,a.conversation,null,null]),{code:'PT404'});
 assert.equal((await rpc('private_archive',[secondNew,null])).items.length,0);
 assert.equal((await rpc('private_archive',[next,null])).items.length,1);
 assert.equal((await db.query('select count(*)::int n from g19_private.private_messages')).rows[0].n,3);
});
test('Private delivery selects only recipient devices, never bodies; legacy reads/presence cannot consume private state',async t=>{
 const {db,rpc,token,pair,send}=await setup(t);const second=await pair(token[2],2);
 for(const [i,device]of[token[1],token[2],second,token[3],token[4]].entries())await rpc('push_subscription',[device,'https://fcm.googleapis.com/fcm/send/private-test-'+i,'A'.repeat(87),'B'.repeat(22),['messages']]);
 await rpc('notification_activity',[token[2],randomUUID(),true,null,[]]);
 const a=await send(token[1],2,'SECRET CONTENT NEVER IN PUSH');
 assert.equal((await rpc('notifications',[token[2],['messages']])).items.length,0);
 await rpc('notification_read',[token[2],null,['messages']]);await rpc('notification_activity',[token[2],randomUUID(),true,999999,[]]);
 assert.equal((await rpc('notifications_v2',[token[2],['messages']])).unread,1);
 assert.equal((await rpc('notifications_v2',[token[3],['messages']])).unread,0);
 const batch=await rpc('push_take',[],'service_role');assert.equal(batch.length,2);assert.ok(batch.every(x=>x.kind==='private'&&x.room===1&&x.message===null));
 assert.ok(!JSON.stringify(batch).includes('SECRET CONTENT'));
 assert.equal(pushPayload(batch[0]).body,'Nowa wiadomość prywatna od pokoju nr 1');
 await rpc('notification_read_v2',[token[2],null,null]);
 assert.equal((await rpc('notifications_v2',[token[2],['messages']])).unread,1);
 await rpc('notification_read_v2',[token[2],null,['messages']]);
 assert.equal((await rpc('private_list',[second])).unread,0);
 assert.equal((await rpc('notifications_v2',[second,['messages']])).unread,0);
 assert.equal(await rpc('private_delivery_active',[batch[0].id],'service_role'),false);
 await assert.rejects(rpc('private_delivery_active',[batch[0].id]),{code:'42501'});
});
test('General replies preserve idempotency, source navigation, normal sends and reactions',async t=>{
 const {rpc,token,freeRate,db}=await setup(t);const first=await rpc('send',[token[1],randomUUID(),'Сообщение общего чата']);await freeRate();
 const key=randomUUID();const reply=await rpc('send_reply',[token[2],key,'Ответ',first]);
 assert.equal(await rpc('send_reply',[token[2],key,'Ответ',first]),reply);
 await assert.rejects(rpc('send_reply',[token[2],key,'Ответ',null]),{code:'PT409'});
 const rows=(await rpc('read',[token[3],null,null])).messages;assert.equal(rows[1].reply.id,first);
 assert.equal((await rpc('general_message',[token[3],first])).focusId,first);
 await rpc('react',[token[3],reply,1]);assert.equal((await rpc('read',[token[1],null,null])).messages[1].up,1);
 const before=(await db.query('select count(*)::int n from g19_private.messages')).rows[0].n;
 await freeRate();await assert.rejects(rpc('send_reply',[token[1],randomUUID(),'Нет оригинала','9999999']),{code:'PT404'});
 assert.equal((await db.query('select count(*)::int n from g19_private.messages')).rows[0].n,before);
});

test('Old public authors cannot silently become a new private recipient; private originals load outside the latest page',async t=>{
 const {db,rpc,token,send,freeRate,devices,bind}=await setup(t);
 const publicMessage=await rpc('send',[token[1],randomUUID(),'Старый автор']);
 assert.equal((await rpc('read',[token[2],null,null])).messages[0].canPrivate,true);
 const first=await send(token[1],2,'Первый оригинал');
 for(let i=0;i<42;i++)await send(token[1],2,'Строка '+i);
 const last=await send(token[2],1,'Ответ на первую строку',first.id);
 const latest=await rpc('private_read',[token[2],first.conversation,null,null]);
 assert.equal(latest.messages.length,40);assert.equal(latest.messages.some(x=>x.id===first.id),false);assert.equal(latest.hasOlder,true);
 assert.equal((await rpc('private_message',[token[2],first.conversation,first.id])).messages.some(x=>x.id===first.id),true);
 await assert.rejects(rpc('private_send',[token[2],1,(await rpc('private_list',[token[2]])).items.find(x=>x.room===1).peerPeriod,randomUUID(),'Без обхода частоты',null]),{code:'PT429'});
 const current=(await devices(token[1])).find(d=>d.current);const oldGeneration=(await db.query('select generation from g19_private.rooms where room=1')).rows[0].generation;
 await rpc('revoke_device',[token[1],current.id]);await bind(1);
 assert.equal((await db.query('select generation from g19_private.rooms where room=1')).rows[0].generation,oldGeneration);
 assert.equal((await rpc('read',[token[2],null,null])).messages.find(x=>x.id===publicMessage).canPrivate,false);
 assert.equal((await rpc('private_read',[token[2],first.conversation,null,null])).readOnly,true);
 assert.ok(last.id);await freeRate();
});

test('Reply eligibility follows residency across devices and refusals preserve database state',async t=>{
 const {db,rpc,token,pair,send,bind,freeRate}=await setup(t);
 const second=await pair(token[1],1);
 const general=await rpc('send',[token[1],randomUUID(),'Ogólny oryginał']);
 const privateOriginal=await send(token[1],2,'Prywatny oryginał');
 const generalReply=(actor,id,key=randomUUID())=>rpc('send_reply',[actor,key,'Odpowiedź ogólna',id]);
 const state=async()=> (await db.query(`select jsonb_build_object(
  'general',(select jsonb_agg(to_jsonb(m) order by id) from g19_private.messages m),
  'private',(select jsonb_agg(to_jsonb(m) order by id) from g19_private.private_messages m),
  'privateRevision',(select jsonb_agg(to_jsonb(c) order by id) from g19_private.private_conversations c),
  'revision',(select version from g19_private.chat_revision),
  'notifications',(select jsonb_agg(to_jsonb(n) order by id) from g19_private.notification_inbox n),
  'delivery',(select count(*) from g19_private.push_delivery),
  'rate',(select jsonb_agg(next_message_at order by id) from g19_private.devices)) v`)).rows[0].v;
 const refuse=async action=>{
  await freeRate();
  const before=await state();
  await assert.rejects(action,{code:'PT404',message:'reply_unavailable'});
  assert.deepEqual(await state(),before);
 };
 for(const actor of [token[1],second]){
  await refuse(()=>generalReply(actor,general));
  const expected=(await rpc('private_list',[actor])).items.find(x=>x.room===2).peerPeriod;
  await refuse(()=>rpc('private_send',[actor,2,expected,randomUUID(),'Prywatna odpowiedź',privateOriginal.id]));
 }
 await refuse(()=>generalReply(token[2],'9999999'));
 await refuse(async()=>{
  const expected=(await rpc('private_list',[token[2]])).items.find(x=>x.room===1).peerPeriod;
  return rpc('private_send',[token[2],1,expected,randomUUID(),'Brak oryginału',randomUUID()]);
 });
 const key=randomUUID(), reply=await generalReply(token[2],general,key);
 const generation=(await db.query('select generation from g19_private.rooms where room=1')).rows[0].generation;
 await db.query('select public.g19_admin_change_resident(1,$1,2)',[generation]);
 await refuse(()=>generalReply(token[2],general));
 const newcomer=await bind(1);
 await refuse(()=>generalReply(token[2],general));
 assert.equal(await generalReply(token[2],general,key),reply);
 const history=(await rpc('read',[newcomer,null,null])).messages;
 assert.equal(history.find(m=>m.id===reply).reply.id,general);
});

test('Reply migration and rollback preserve stored rows, RPC grants and RLS',async t=>{
 const {readFile}=await import('node:fs/promises');
 const {db,rpc,token,send}=await setup(t);
 await rpc('send',[token[1],randomUUID(),'Zapis ogólny']);
 await send(token[2],1,'Zapis prywatny');
 const migration=await readFile(new URL('../supabase/history/001-025/202611270025_reply_eligibility.sql',import.meta.url),'utf8');
 const rollback=await readFile(new URL('../supabase/maintenance/rollback-reply-eligibility.sql',import.meta.url),'utf8');
 const metadata=async()=> (await db.query(`select p.oid::text,p.proname,p.proacl::text,p.prosecdef,p.proconfig
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname in ('g19_send_reply','g19_private_send','g19_legacy_send') order by p.proname`)).rows;
 const policies=async()=> (await db.query("select * from pg_policies where schemaname='g19_private' order by tablename,policyname")).rows;
 const contents=async()=> (await db.query(`select (select jsonb_agg(to_jsonb(m) order by id) from g19_private.messages m) as general,
  (select jsonb_agg(to_jsonb(m) order by id) from g19_private.private_messages m) as private,
  (select bool_and(relrowsecurity) from pg_class where oid in ('g19_private.messages'::regclass,'g19_private.private_messages'::regclass)) as rls`)).rows;
 const functions=async()=> (await db.query("select proname,prosrc from pg_proc where pronamespace='public'::regnamespace and proname in ('g19_send_reply','g19_private_send') order by proname")).rows;
 const before=await contents(), grants=await metadata(), rls=await policies(), hardened=await functions();
 assert.equal(before[0].rls,true);
 const acl=(await db.query(`select role,
  has_table_privilege(role,'g19_private.messages','INSERT') as general,
  has_table_privilege(role,'g19_private.private_messages','INSERT') as private
  from unnest(array['anon','authenticated','service_role']) as role`)).rows;
 assert.ok(acl.every(row=>!row.general&&!row.private));
 await db.exec(rollback);
 assert.notDeepEqual(await functions(),hardened);
 assert.deepEqual(await metadata(),grants);
 assert.deepEqual(await contents(),before);
 await db.exec(migration);
 assert.deepEqual(await functions(),hardened);
 assert.deepEqual(await metadata(),grants);
 assert.deepEqual(await contents(),before);
 assert.deepEqual(await policies(),rls);
});
