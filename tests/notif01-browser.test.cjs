const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { readFile, mkdir } = require('node:fs/promises');
const { createServer } = require('node:http');
const { resolve, extname, join } = require('node:path');
const { test } = require('node:test');
const { chromium } = require('playwright');

test('NOTIF-01 browser, local SQL, secure previews, pane routing, offline expiry and screenshots', async t => {
  const { setupPrivateDatabase } = await import('./helpers/private-database.mjs');
  const { db, rpc, token, pair, freeRate, send } = await setupPrivateDatabase(t);
  const migration = resolve(__dirname, '../supabase/migrations/202612040001_notif01.sql');
  await db.exec(await readFile(migration, 'utf8'));
  const phone = await pair(token[1], 1);
  const root = process.env.G19_TEST_DIST || resolve(__dirname, '..');
  const server = createServer(async (req, res) => {
    const url = new URL(req.url, 'http://localhost');
    const name = url.pathname.slice(1) || 'index.html';
    try {
      const fixtureConfig = 'window.goleszanDiscussionsConfig={url:"https://localnotif.supabase.co",publishableKey:"sb_publishable_testing"};';
      const mime = { '.js':'application/javascript', '.css':'text/css', '.html':'text/html', '.json':'application/json',
        '.svg':'image/svg+xml', '.png':'image/png', '.webp':'image/webp' };
      const bytes = name === 'dyskusje/config.js' ? fixtureConfig : await readFile(join(root,name));
      res.writeHead(200, { 'Content-Type': mime[extname(name)] || 'application/octet-stream' }).end(bytes);
    } catch { res.writeHead(404).end(); }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => {server.closeAllConnections();server.close(resolve);}));
  const origin = 'http://127.0.0.1:' + server.address().port;
  const browser = await chromium.launch({executablePath:process.env.CHROME_PATH, args:['--no-sandbox']});
  t.after(() => browser.close());

  await freeRate();
  await rpc('send',[token[2],randomUUID(),'Pierwsza wiadomość ogólna do wszystkich mieszkańców']);
  const privateFromTwo = await send(token[2],1,'<img onerror=alert(1)> wiadomość prywatna');
  await send(token[3],1,'Czy możemy zamienić termin dyżuru?');
  await send(token[4],1,'Dziękuję za odpowiedź!');
  const open = async (credential, theme, viewport, mapInbox = value => value, serviceWorkers = 'block') => {
    const context = await browser.newContext({viewport,serviceWorkers});
    let offline = false;
    await context.addInitScript(({credential,theme}) => {
      if (!localStorage.getItem('goleszan19-discussion-device')) localStorage.setItem('goleszan19-discussion-device',credential);
      localStorage.setItem('cleaning-theme',theme);
    },{credential,theme});
    await context.route('**/*',async route => {
      const url = new URL(route.request().url());
      if (offline) return route.abort('internetdisconnected');
      if (url.origin === origin) return route.continue();
      if (url.origin !== 'https://localnotif.supabase.co' || !url.pathname.startsWith('/rest/v1/rpc/g19_')) return route.abort();
      const name = url.pathname.split('/').at(-1).slice(4);
      try {
        assert.match(name,/^[a-z][a-z0-9_]*$/);
        const params = route.request().postDataJSON() || {};
        const definitions = (await db.query(`select proargnames from pg_proc p join pg_namespace n on n.oid=p.pronamespace
          where n.nspname='public' and p.proname=$1`,['g19_'+name])).rows;
        if (definitions.length !== 1) throw Error('Unsupported local RPC');
        const args = definitions[0].proargnames || [];
        const data = name === 'rooms' ? (await db.query('select * from public.g19_rooms()')).rows
          : await rpc(name, args.map(arg => params[arg] ?? null));
        await route.fulfill({ json:name === 'notification_view_v3' ? mapInbox(data) : data });
      } catch (error) { await route.fulfill({status:400,json:{message:error.message,code:error.code}}); }
    });
    const page = await context.newPage();
    const errors = [];
    const dialogs = [];
    page.on('pageerror', error => errors.push(error.message));
    page.on('dialog', async dialog => { dialogs.push(dialog.message()); await dialog.dismiss(); });
    await page.goto(origin+'/');
    return { page,context,errors,dialogs,disableNetwork:async()=>{
      offline=true;
      await context.setOffline(true);
    } };
  };

  const a = await open(token[1],'dark',{width:1440,height:960});
  const outputs = process.env.G19_NOTIF_SCREENSHOTS;
  if (outputs) await mkdir(outputs,{recursive:true});
  async function expectInbox(page, count) {
    await page.locator('#notification-open').click();
    await page.waitForFunction(count => document.querySelectorAll('#notification-list li').length === count,count);
  }
  await expectInbox(a.page,4);
  assert.equal(await a.page.locator('#notification-count').textContent(),'4');
  assert.equal(await a.page.locator('#chat-count').textContent(),'4');
  assert.equal(await a.page.locator('#notification-list img').count(),0);
  assert.ok((await a.page.locator('#notification-list').textContent()).includes('<img onerror=alert(1)>'));
  assert.deepEqual(a.dialogs,[]);
  assert.deepEqual(await a.page.locator('#notification-list .notification-message-count').allTextContents(),['1','1','1','1']);

  await a.page.locator('#notification-read-all').click();
  await a.page.locator('#notification-list a[data-unread]').first().waitFor({state:'hidden'});
  assert.equal(await a.page.locator('#notification-list li').count(),4);
  assert.equal(await a.page.locator('#chat-count').textContent(),'4');

  // Emulate an unfocused tab deterministically in headless Chrome without changing the app.
  await a.page.evaluate(() => {window.notifFixtureFocused=false;document.hasFocus=()=>window.notifFixtureFocused;});
  await a.page.locator('#notification-list a[href="#dyskusje"]').click();
  await a.page.locator('#discussion-history [data-message]').first().waitFor();
  assert.equal((await rpc('notification_view_v3',[phone])).chatUnread,4);
  await a.page.evaluate(() => {window.notifFixtureFocused=true;window.dispatchEvent(new Event('focus'));});
  await a.page.waitForFunction(() => document.getElementById('chat-count').textContent==='3');
  assert.equal((await rpc('notification_view_v3',[phone])).chatUnread,3);
  await expectInbox(a.page,3);
  await a.page.locator('#notification-list a[href$="'+privateFromTwo.conversation+'"]').click();
  await a.page.locator('#private-dialog-view').waitFor();
  await a.page.waitForFunction(() => document.getElementById('chat-count').textContent==='2');
  assert.equal((await rpc('notification_view_v3',[phone])).chatUnread,2);

  const deviceId=(await db.query('select id from g19_private.devices where token_hash=g19_private.token_hash($1)',[token[1]])).rows[0].id;
  await db.query(`insert into g19_private.announcements(id,title,content,state,published_at,expires_at)
    values('soon','Ogłoszenie testowe','[]','published',now(),now()+interval '8 seconds')`);
  await db.query(`insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at)
    values($1,'announcements','soon','Ogłoszenie testowe','opis','#ogloszenie-soon',now())`,[deviceId]);
  await a.page.goto(origin+'/');
  await expectInbox(a.page,3);
  await a.context.setOffline(true);
  await a.page.locator('#notification-list').getByText('Ogłoszenie testowe',{exact:true}).waitFor({state:'hidden',timeout:12000});
  assert.equal(await a.page.locator('#notification-list li').count(),2);
  assert.equal(await a.page.locator('#chat-count').textContent(),'2');
  await a.context.setOffline(false);
  await a.page.reload();
  await expectInbox(a.page,2);
  assert.equal(await a.page.evaluate(()=>localStorage.getItem('goleszan19-discussion-device')),token[1]);
  assert.deepEqual(a.errors,[]);
  assert.deepEqual(a.dialogs,[]);
  await a.context.close();

  // Reset only the synthetic recipient's cursors before seeding the visual scenarios.
  for (const [conversation,seq] of (await db.query(`select m.conversation_id,max(m.seq)::text as seq
    from g19_private.private_messages m
    join g19_private.private_members member using(conversation_id)
    where member.room=1 group by m.conversation_id`)).rows.map(row=>[row.conversation_id,row.seq])) {
    await rpc('private_seen_v3',[token[1],conversation,seq]);
  }
  for (let i=0;i<50;i++) {
    await freeRate();
    await rpc('send',[token[3],randomUUID(),i===49?'Czy ktoś kupił worki?':'Ustalenia dotyczące sprzątania.']);
  }
  for (let i=0;i<4;i++) await send(token[2],1,i===3?'Dobrze, rozumiem.':'Ustalenia dotyczące terminu.');
  for (let i=0;i<2;i++) await send(token[4],1,i===1?'Dziękuję za odpowiedź!':'Czy pasuje sobota?');

  const modes = [
    ['dark','dark',{width:1440,height:960}],
    ['light','light',{width:1440,height:960}],
    ['mobile','light',{width:390,height:844}]
  ];
  async function capture(state, rowCount, noticeCount, highlighted) {
    for (const [label,theme,viewport] of modes) {
      const captureViewport=state==='mixed' && label==='mobile' ? {width:viewport.width,height:1000} : viewport;
      const fixture=await open(token[1],theme,captureViewport);
      const page=fixture.page;
      await expectInbox(page,rowCount);
      assert.equal(await page.locator('#notification-count').textContent(),String(noticeCount));
      assert.equal(await page.locator('#notification-count').isVisible(),noticeCount>0);
      assert.equal(await page.locator('#chat-count').textContent(),'56');
      assert.equal(await page.locator('#notification-list a[data-unread]').count(),highlighted);
      const headings=await page.locator('#notification-list .notification-item-heading--counted').evaluateAll(nodes=>
        nodes.map(node=>[node.querySelector('strong').textContent,node.querySelector('.notification-message-count').textContent]));
      assert.deepEqual(headings,[['Pokój nr 4','2'],['Pokój nr 2','4'],['Dyskusje · Ogólne','50']]);
      if (state==='mixed') {
        for (const title of ['Twój dyżur sprzątania','Nieodbyty dyżur','Ważne ogłoszenie']) {
          assert.equal(await page.locator('#notification-list strong').getByText(title,{exact:true}).count(),1);
        }
      }
      assert.equal(await page.locator('#notification-list').getByText(/<img/).count(),0);
      const lastTimestampVisible = await page.locator('#notification-list').evaluate(list =>
        list.lastElementChild.querySelector('time').getBoundingClientRect().bottom <= list.getBoundingClientRect().bottom);
      assert.equal(lastTimestampVisible,true);
      if(outputs) await page.screenshot({path:join(outputs,state+'-'+label+'.png')});
      assert.deepEqual(fixture.errors,[]);
      assert.deepEqual(fixture.dialogs,[]);
      await fixture.context.close();
    }
  }

  await capture('unread',3,3,3);
  const markAll=await open(token[1],'dark',{width:1440,height:960});
  await expectInbox(markAll.page,3);
  await markAll.page.locator('#notification-read-all').click();
  await markAll.page.locator('#notification-read-all').waitFor({state:'hidden'});
  await markAll.context.close();
  await capture('acknowledged',3,0,0);

  const request=randomUUID();
  await db.query(`insert into g19_private.manual_duty_push(request_id,room,starts_on,missed,created_at)
    values($1,1,current_date-7,true,now()-interval '2 hours')`,[request]);
  const start=(await db.query(`select day::date::text as start
    from generate_series(current_date,current_date+28,'1 day') day
    where g19_private.valid_duty(1,day::date) order by day limit 1`)).rows[0].start;
  await db.query(`insert into g19_private.announcements(id,title,content,state,published_at)
    values('visual-notice','Przegląd instalacji wodnej','[]','published',now())`);
  await db.query(`insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at)
    values ($1,'duties',$2,'Twój dyżur sprzątania','Pokój nr 1 · najbliższy weekend','#calendar-title',now()),
      ($1,'duties',$3,'Nieodbyty dyżur','Pokój nr 1 · przypomnienie administratora','#calendar-title',now()-interval '2 hours'),
      ($1,'announcements','visual-notice','Ważne ogłoszenie','Przegląd instalacji wodnej','#ogloszenie-visual-notice',now()-interval '1 hour')`,
    [deviceId,start,'manual:'+request]);
  await db.query(`insert into g19_private.manual_duty_recipients(request_id,notification_id)
    select $1,id from g19_private.notification_inbox where device_id=$2 and event_key=$3`,[request,deviceId,'manual:'+request]);
  await capture('mixed',6,3,3);

  for (const theme of ['dark','light']) {
    const wideCount=await open(token[1],theme,{width:320,height:780},value=>({
      ...value,items:value.items.map(item=>item.target==='#dyskusje'
        ?{...item,count:128,title:'Bardzo długa nazwa ogólnej rozmowy mieszkańców budynku'}
        :item)
    }));
    await expectInbox(wideCount.page,6);
    const heading=wideCount.page.locator('#notification-list a[href="#dyskusje"] .notification-item-heading--counted');
    assert.equal(await heading.locator('.notification-message-count').textContent(),'128');
    const boxes=await heading.evaluate(node=>{
      const title=node.querySelector('strong').getBoundingClientRect();
      const count=node.querySelector('.notification-message-count').getBoundingClientRect();
      return {titleRight:title.right,countLeft:count.left,countRight:count.right,rowRight:node.getBoundingClientRect().right};
    });
    assert.ok(boxes.titleRight<boxes.countLeft && boxes.countRight<=boxes.rowRight,JSON.stringify(boxes));
    assert.deepEqual(wideCount.errors,[]);
    await wideCount.context.close();
  }
  const offlineFixture=await open(token[1],'dark',{width:1440,height:960},undefined,'allow');
  await offlineFixture.page.waitForFunction(()=>navigator.serviceWorker.controller?.state==='activated');
  await expectInbox(offlineFixture.page,6);
  await offlineFixture.disableNetwork();
  assert.equal(await offlineFixture.page.locator('.notification-message-count').count(),3);
  const offlinePage=await offlineFixture.context.newPage();
  const response=await offlinePage.goto(origin+'/');
  assert.equal(response.status(),200);
  assert.equal(response.fromServiceWorker(),true);
  await offlinePage.locator('#notification-open').click();
  assert.equal(await offlinePage.locator('.notification-message-count').count(),0);
  assert.equal(await offlinePage.locator('#chat-count').isVisible(),false);
  assert.equal(await offlinePage.locator('#notification-count').isVisible(),false);
  assert.equal(await offlinePage.evaluate(()=>localStorage.getItem('goleszan19-discussion-device')),token[1]);
  await offlineFixture.context.close();
  t.diagnostic('4/2/50, mark-all, mixed list, literal preview, 128 at 320px, in-memory and fresh offline states');
});
