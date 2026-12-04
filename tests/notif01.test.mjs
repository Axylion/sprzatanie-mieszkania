import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { setupPrivateDatabase } from './helpers/private-database.mjs';

const migration = new URL('../supabase/migrations/202612040001_notif01.sql', import.meta.url);

async function apply(db) {
  await db.exec('BEGIN;\n' + await readFile(migration, 'utf8') + '\nCOMMIT;');
}

const groups = snapshot => snapshot.items.filter(item => item.kind === 'group');

test('NOTIF-01 group projection, acknowledgement, reads, delivery state and device isolation', async t => {
  const { db, rpc, token, pair, freeRate, send, bind } = await setupPrivateDatabase(t);
  const oldCapabilities = await rpc('chat_capabilities');
  const second = await pair(token[1], 1);
  const subscription = ['https://fcm.googleapis.com/fcm/send/notif01-fixture', 'A'.repeat(87), 'B'.repeat(22)];
  await rpc('push_subscription', [token[1], ...subscription, ['messages']]);
  await rpc('notification_preferences', [token[1], ['messages'], true]);
  const registration = async () => (await db.query(`select jsonb_build_object(
    'device', (select jsonb_agg(to_jsonb(d)-'next_message_at' order by id) from g19_private.devices d),
    'subscriptions', (select jsonb_agg(to_jsonb(s) order by device_id) from g19_private.push_subscriptions s)
  ) as value`)).rows[0].value;
  const before = await registration();
  const ids = [];
  for (let i = 1; i <= 50; i++) {
    await freeRate();
    ids.push(await rpc('send', [token[2], randomUUID(), 'Ogólne ' + i]));
  }
  await freeRate();
  await rpc('send', [second, randomUUID(), 'Własna wiadomość']);
  const privateFirst = await send(token[2], 1, 'Początek pierwszego wątku');
  await send(token[2], 1, 'Ciąg dalszy pierwszego wątku');
  for (let i = 0; i < 4; i++) await send(token[3], 1, 'Pokój trzy ' + i);
  const other = await send(token[4], 1, '<img src=x onerror=alert(1)> ' + 'tekst '.repeat(200));
  await send(second, 4, 'Własna wiadomość prywatna');
  const otherRoom = await send(token[2], 3, 'Wyłącznie 2 i 3');
  await apply(db);
  assert.deepEqual(await rpc('chat_capabilities'), { ...oldCapabilities, notificationInboxV3: true });

  const view = (key = token[1]) => rpc('notification_view_v3', [key]);
  const initial = await view();
  assert.equal(initial.unread, 4);
  assert.equal(initial.chatUnread, 57);
  assert.equal(groups(initial).length, 4);
  assert.deepEqual(groups(initial).map(item => item.count).sort((a,b) => a-b), [1,2,4,50]);
  assert.ok(groups(initial).every(item => item.createdAt && item.target.startsWith('#dyskusje')));
  const preview = groups(initial).find(item => item.target.endsWith(other.conversation));
  assert.equal(preview.description.length, 120);
  assert.ok(preview.description.startsWith('<img '));
  assert.ok(!JSON.stringify(initial).includes('Wyłącznie 2 i 3'));
  assert.ok(!JSON.stringify(initial).includes('Własna wiadomość'));
  await assert.rejects(rpc('private_seen_v3',[token[1],otherRoom.conversation,otherRoom.seq]), {code:'PT404'});
  await assert.rejects(view('0'.repeat(64)), {code:'PT401'});
  await assert.rejects(rpc('notification_view_v3',[token[1]],'authenticated'), {code:'42501'});
  await assert.rejects(db.transaction(async tx => {
    await tx.exec('set local role anon');
    await tx.exec('select * from g19_private.notification_group_ack');
  }), {code:'42501'});

  const pushBefore = (await db.query('select count(*) as count from g19_private.push_delivery')).rows[0].count;
  await rpc('notification_ack_v3',[token[1],initial.ordinaryUnread,JSON.stringify(initial.groupsThrough)]);
  const acknowledged = await view();
  assert.equal(acknowledged.unread, 0);
  assert.equal(acknowledged.chatUnread, 57);
  assert.deepEqual(groups(acknowledged).map(item => item.read), [true,true,true,true]);
  assert.equal((await view(second)).chatUnread, 57);
  assert.equal((await db.query('select count(*) as count from g19_private.push_delivery')).rows[0].count, pushBefore);

  await freeRate();
  const latest = await rpc('send',[token[2],randomUUID(),'Nowe ogólne']);
  await rpc('notification_ack_v3',[token[1],initial.ordinaryUnread,JSON.stringify(initial.groupsThrough)]);
  assert.equal((await view()).unread, 1);
  assert.equal(groups(await view()).find(item => item.target === '#dyskusje').count, 51);
  await rpc('general_seen_v3',[token[1],ids[24]]);
  assert.equal(groups(await view(second)).find(item => item.target === '#dyskusje').count, 26);
  await rpc('general_seen_v3',[second,latest]);
  await rpc('general_seen_v3',[token[1],ids[0]]);
  assert.equal((await view()).chatUnread, 7);
  assert.equal(groups(await view()).length, 3);

  await rpc('private_seen_v3',[token[1],privateFirst.conversation,privateFirst.seq]);
  const partial = groups(await view(second)).find(item => item.target.endsWith(privateFirst.conversation));
  assert.equal(partial.count,1);
  assert.equal(partial.description,'Ciąg dalszy pierwszego wątku');
  await rpc('private_activity',[second,randomUUID(),privateFirst.conversation,'2',true]);
  assert.deepEqual(groups(await view()).map(item => item.count).sort((a,b) => a-b),[1,4]);
  assert.deepEqual(await registration(), before);
  const room = 2;
  const generation = (await db.query('select generation from g19_private.rooms where room=$1',[room])).rows[0].generation;
  await db.query('select public.g19_admin_change_resident($1,$2,1)',[room,generation]);
  const replacement = await bind(room);
  const replacementMessage = await send(replacement,1,'Nowy mieszkaniec pokoju dwa');
  assert.equal(groups(await view()).filter(item => item.title === 'Pokój nr 2').length,1);
  assert.ok(groups(await view()).some(item => item.target.endsWith(replacementMessage.conversation)));
});

test('NOTIF-01 TTL with legacy metadata, Warsaw DST, before/after and unchanged calendar', async t => {
  const { db, rpc, token } = await setupPrivateDatabase(t);
  const device = (await db.query('select id from g19_private.devices where token_hash=g19_private.token_hash($1)',[token[1]])).rows[0].id;
  await db.query(`insert into g19_private.announcements(id,title,content,state,created_at,published_at,expires_at)
    values ('limited','limited','[]','published',now()-interval '10 days',now()-interval '10 days',now()+interval '1 hour'),
      ('unlimited','unlimited','[]','published',now()-interval '40 days',now()-interval '40 days',null)`);
  await db.query(`insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at,received_at)
    values ($1,'announcements','limited','Ograniczone','opis','#ogloszenie-limited',now()-interval '10 days',now()-interval '1 day'),
      ($1,'announcements','unlimited','Bezterminowe','opis','#ogloszenie-unlimited',now()-interval '40 days',now()-interval '29 days'),
      ($1,'duties','2026-03-xx','Twój dyżur sprzątania','opis','#calendar-title',now()-interval '3 years',now()),
      ($1,'duties','test-v0','Stary test','opis','#calendar-title',now()-interval '3 years',now())`,[device]);
  const dutyDates = (await db.query(`select
    (select max(d)::date::text from generate_series(current_date-40,current_date,'1 day') d where g19_private.valid_duty(1,d::date)) as past,
    (select min(d)::date::text from generate_series(current_date+1,current_date+45,'1 day') d where g19_private.valid_duty(1,d::date)) as future`)).rows[0];
  const manual = randomUUID();
  await db.query(`insert into g19_private.manual_duty_push(request_id,room,starts_on,missed,created_at)
    values($1,1,$2,true,now()-interval '167 hours')`,[manual,dutyDates.past]);
  await db.query(`insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at)
    values ($1,'duties',$2,'Niewykonany','opis','#calendar-title',now()),
      ($1,'duties',$3,'Twój dyżur sprzątania','opis','#calendar-title',now()),
      ($1,'duties',($4::date-28)::text,'Twój dyżur sprzątania','stary dyżur','#calendar-title',now())`,[device,'manual:'+manual,dutyDates.future,dutyDates.past]);
  await db.query(`insert into g19_private.manual_duty_recipients(request_id,notification_id)
    select $1,id from g19_private.notification_inbox where device_id=$2 and event_key=$3`,[manual,device,'manual:'+manual]);
  await db.query('insert into g19_private.missed_duties values(1,$1)',[dutyDates.past]);
  await apply(db);
  const view = () => rpc('notification_view_v3',[token[1]]);
  assert.equal((await view()).unread,6);
  assert.equal((await view()).announcementsUnread,2);
  assert.equal((await view()).expirations.length,4);
  const expiry = async key => (await db.query(`select deadline.expires_at from g19_private.notif01_deadlines deadline
    join g19_private.notification_inbox inbox using(id) where inbox.event_key=$1`,[key])).rows[0].expires_at.toISOString();
  for (const [season,next] of [['2026-03-29','2026-03-30'],['2026-10-25','2026-10-26']]) {
    const data = (await db.query(`select ($1::date)::timestamp at time zone 'Europe/Warsaw' as change,
      ($2::date)::timestamp at time zone 'Europe/Warsaw' as following`,[season,next])).rows[0];
    assert.equal((data.following-data.change)/3600000,season.includes('-03-')?23:25);
  }
  const exact = (await db.query(`select ($1::date+5)::timestamp at time zone 'Europe/Warsaw' as expires`,[dutyDates.future])).rows[0].expires;
  assert.equal(await expiry(dutyDates.future),exact.toISOString());
  await db.exec(`update g19_private.announcements set expires_at=now() where id='limited';
    update g19_private.notification_inbox set received_at=now()-interval '168 hours' where event_key like 'manual:%';
    update g19_private.notification_inbox set received_at=now()-interval '720 hours' where event_key='unlimited'`);
  const result = await view();
  assert.equal(result.announcementsUnread,0);
  assert.ok(!result.items.some(item => ['Ograniczone','Bezterminowe','Niewykonany'].includes(item.title)));
  assert.ok(result.items.some(item => item.title === 'Stary test'));
  assert.deepEqual(await rpc('missed_duties'), [{room:1,startsOn:dutyDates.past}]);
  const inventory = (await db.query(`select reason,count(*)::int as expired from g19_private.notif01_deadlines
    where expires_at <= statement_timestamp() group by reason order by reason`)).rows;
  assert.deepEqual(inventory,[
    {reason:'announcement_limited',expired:1},{reason:'announcement_unlimited',expired:1},{reason:'duty_missed',expired:1},
    {reason:'duty_upcoming',expired:1}
  ]);
  assert.equal((await db.query('select count(*)::int as records from g19_private.notification_inbox')).rows[0].records,7);
  t.diagnostic('Synthetic preliminary inventory: ' + JSON.stringify(inventory));
});
