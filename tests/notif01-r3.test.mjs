import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {test} from 'node:test';
import {setupPrivateDatabase} from './helpers/private-database.mjs';
const sql=await readFile(new URL('../supabase/migrations/202612040001_notif01.sql', import.meta.url),'utf8');
async function apply(db){await db.exec('BEGIN;\n'+sql+'\nCOMMIT;');}
const groups=s=>s.items.filter(x=>x.kind==='group');
const general=s=>groups(s).find(x=>x.target==='#dyskusje');
const relevant=(snap,id)=>groups(snap).find(x=>x.target.endsWith(id));
async function gen(env,from,body){await env.freeRate();return env.rpc('send',[env.token[from],randomUUID(),body]);}

test('migration and a two-device mixed-client timeline',async t=>{
 const e=await setupPrivateDatabase(t),{db,rpc,token,pair,send}=e;const old=token[1],next=await pair(old,1),tab=randomUUID();
 const seen=await gen(e,2,'already seen in legacy general chat');
 await rpc('notification_activity_v2',[old,tab,true,seen,[]]);
 const unseen=await gen(e,2,'unseen on legacy client');
 const first=await send(token[2],1,'private one');
 const second=await send(token[2],1,'private two');
 await rpc('private_activity',[old,tab,first.conversation,first.seq,true]);
 assert.equal((await rpc('chat_navigation_count',[old,seen])).unread,1);
 assert.equal((await rpc('chat_navigation_count',[old,null])).unread,0);
 await apply(db);
 const view=k=>rpc('notification_view_v3',[k]);
 assert.equal((await db.query('select count(*)::int as n from g19_private.general_read_cursors')).rows[0].n,0);
 assert.equal(general(await view(next)).count,2);
 assert.equal(relevant(await view(next),first.conversation).count,1);
 t.diagnostic('Legacy 1 genuinely unread -> r2 2 general; old private partial read remains 1.');
 await rpc('notification_activity_v2',[old,tab,true,unseen,[]]);
 assert.equal((await rpc('chat_navigation_count',[old,unseen])).unread,0);
 assert.equal(general(await view(next)).count,2);
 const x=await view(next);
 await rpc('notification_ack_v3',[next,x.ordinaryUnread,JSON.stringify(x.groupsThrough)]);
 assert.equal(relevant(await view(next),first.conversation).count,1);
 assert.equal(relevant(await view(next),first.conversation).read,true);
 await rpc('private_activity',[old,tab,second.conversation,second.seq,true]);
 assert.equal(relevant(await view(next),first.conversation),undefined);
 const third=await send(token[2],1,'private three, not viewed');
 assert.ok(relevant(await view(next),third.conversation));
 await rpc('notification_read_v2',[old,null,['duties','messages','announcements']]);
 assert.equal(relevant(await view(next),third.conversation).count,1);
 assert.equal(relevant(await view(next),third.conversation).read,false);
 await rpc('private_activity',[old,tab,third.conversation,third.seq,true]);
 assert.equal(relevant(await view(next),third.conversation),undefined);
 t.diagnostic('Legacy general read remains browser-local; genuine private reading syncs, legacy mark-all cannot hide the group.');
 await rpc('general_seen_v3',[next,unseen]);
 assert.equal(general(await view(old)),undefined);
 assert.equal(general(await view(next)),undefined);
 assert.equal((await rpc('chat_navigation_count',[old,seen])).unread,1);
 const newer=await gen(e,2,'next unread');
 assert.equal(general(await view(old)).count,1);
 await rpc('general_seen_v3',[old,seen]);
 assert.equal(general(await view(next)).count,1);
 await rpc('general_seen_v3',[old,newer]);
 assert.equal(general(await view(next)),undefined);
 const counts=async()=> (await db.query(`select
   (select count(*)::int from g19_private.messages) as general,
   (select count(*)::int from g19_private.private_messages) as private,
   (select count(*)::int from g19_private.devices) as devices`)).rows[0];
 const beforeReturn=await counts();
 // Simulate returning to UI-08-r4, using only the legacy inbox and chat APIs.
 await rpc('notification_read_v2',[old,null,['duties','messages','announcements']]);
 assert.equal((await rpc('read',[old,null,null])).messages.length,3);
 assert.equal((await rpc('private_read',[old,first.conversation,null,null])).messages.length,3);
 assert.deepEqual(await counts(),beforeReturn);
 assert.equal(groups(await view(next)).length,0);
 t.diagnostic('Both v3 clients retain read state; returning to legacy APIs preserves messages, devices and cursors.');
});

test('seven days from inbox insertion for delayed and failed push',async t=>{
 const {db,rpc,token}=await setupPrivateDatabase(t);await apply(db);
 const device=(await db.query('select id from g19_private.devices where token_hash=g19_private.token_hash($1)',[token[1]])).rows[0].id;
 for(const outcome of ['sent','failed']){
  const job=randomUUID(),lease=randomUUID();
  await db.query("insert into g19_private.manual_duty_push(request_id,room,starts_on,missed,created_at) values ($1,1,current_date-7,true,clock_timestamp()-interval '2 minutes')",[job]);
  const n=(await db.query("insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at) values($1,'duties',$2,'fixture','fixture','#calendar-title',now()-interval '2 minutes') returning id",[device,'manual:'+job])).rows[0].id;
  await db.query('insert into g19_private.manual_duty_recipients(request_id,notification_id) values($1,$2)',[job,n]);
  await db.query("insert into g19_private.push_delivery(notification_id,attempts,lease,endpoint) values($1,1,$2,'https://push.invalid/test')",[n,lease]);
  await rpc('push_finish',[n,lease,outcome],'service_role');
  const {age,left,recorded}=(await db.query(`select extract(epoch from clock_timestamp()-j.created_at)::int age,
    extract(epoch from d.expires_at-clock_timestamp())::int as left, r.outcome as recorded
    from g19_private.notif01_deadlines d join g19_private.manual_duty_recipients r on r.notification_id=d.id
    join g19_private.manual_duty_push j using(request_id) where d.id=$1`,[n])).rows[0];
  assert.equal(recorded,outcome);assert.ok(age>=120 && left>=604799 && left<=604800);
  assert.ok((await rpc('notification_view_v3',[token[1]])).items.some(i=>i.id===String(n)));
  t.diagnostic(outcome+': job age '+age+'s, remaining '+left+'s out of 604800; visible after '+outcome);
 }
});

test('50+ notices, invalid RPC input, peer and generation isolation',async t=>{
 const {db,rpc,token,send,bind,freeRate} = await setupPrivateDatabase(t);
 const privateMessage=await send(token[2],1,'Preview restricted to rooms 1 and 2');
 await apply(db);
 const actor=(await db.query('select id, generation from g19_private.devices where token_hash=g19_private.token_hash($1)',[token[1]])).rows[0];
 await db.query(`insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at)
 select $1,'duties','fixture:'||i,'Test '||i,'opis','#calendar-title',now()-i*interval '1 second'
 from generate_series(1,63) g(i)`,[actor.id]);
 const view=k=>rpc('notification_view_v3',[k]);
 const before=await view(token[1]);assert.equal(before.items.length,51);assert.equal(before.unread,64);
 assert.equal(before.ordinaryCount,63);
 const expanded=await rpc('notification_view_v3',[token[1],100]);
 assert.equal(expanded.items.length,64);
 assert.equal(new Set(expanded.items.map(i=>i.id)).size,64);
 assert.equal(expanded.ordinaryUnread.length,63);
 assert.equal(before.ordinaryUnread.length,63);
 assert.equal(before.items.filter(i=>i.category==='duties').length,50);
 assert.equal((await view(token[3])).items.length,0);
 await assert.rejects(view('invalid'),{code:'PT401'});
 await assert.rejects(rpc('notification_view_v3',[token[1],0]),{code:'PT400'});
 await assert.rejects(rpc('general_seen_v3',[token[1],'-1']),{code:'PT400'});
 await assert.rejects(rpc('general_seen_v3',[token[1],null]),{code:'PT400'});
 await assert.rejects(rpc('private_seen_v3',[token[3],privateMessage.conversation,privateMessage.seq]),{code:'PT404'});
 await assert.rejects(rpc('private_seen_v3',[token[1],privateMessage.conversation,'999999']),{code:'PT400'});
 await rpc('private_seen_v3',[token[1],privateMessage.conversation,null]);
 assert.equal(relevant(await view(token[1]),privateMessage.conversation).count,1);
 const seed=await gen({db,rpc,token,freeRate},2,'Valid general sequence');
 await rpc('general_seen_v3',[token[1],seed]);
 const errors=[];
 for(const val of ['[]','{"general":"9999999999999999999"}','"bad"']){
  try{await rpc('notification_ack_v3',[token[1],before.ordinaryUnread,val]);assert.fail('expected error');}
  catch(error){assert.equal(error.code,'PT400'); errors.push(error.code);}
 }
 assert.equal((await view(token[1])).unread,64);
 await rpc('notification_ack_v3',[token[3],[],JSON.stringify({[privateMessage.conversation]:privateMessage.seq})]);
 assert.equal((await db.query('select count(*)::int as n from g19_private.notification_group_ack')).rows[0].n,0);
 t.diagnostic('63 ordinary + 1 group -> 51 initially, 64 expanded; 63 ordinary IDs to mark; malformed args '+errors.join(', ')+' atomically leave 64 unchanged.');
 await rpc('notification_ack_v3',[token[1],before.ordinaryUnread,JSON.stringify(before.groupsThrough)]);
 const acknowledged=await view(token[1]);assert.equal(acknowledged.unread,0);assert.equal(acknowledged.items.length,51);
 await rpc('private_seen_v3',[token[1],privateMessage.conversation,privateMessage.seq]);
 const g=await gen({db,rpc,token,freeRate},2,'Old generation general');
 await rpc('general_seen_v3',[token[1],g]);
 await db.query('select public.g19_admin_change_resident(1,$1,1)',[actor.generation]);
 const changed=await bind(1);
 await assert.rejects(view(token[1]), {code:'PT401'});
 await assert.rejects(rpc('private_seen_v3',[changed,privateMessage.conversation,privateMessage.seq]),{code:'PT404'});
 assert.equal((await view(changed)).items.length,0);
 assert.equal((await db.query('select count(*)::int n from g19_private.general_read_cursors')).rows[0].n,1);
 t.diagnostic('Old token rejected; replacement cannot see old private preview/cursor; old generation cursor remains isolated.');
});
