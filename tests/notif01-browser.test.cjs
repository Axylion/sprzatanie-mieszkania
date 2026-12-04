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
  const open = async (credential, theme, viewport) => {
    const context = await browser.newContext({viewport,serviceWorkers:'block'});
    await context.addInitScript(({credential,theme}) => {
      if (!localStorage.getItem('goleszan19-discussion-device')) localStorage.setItem('goleszan19-discussion-device',credential);
      localStorage.setItem('cleaning-theme',theme);
    },{credential,theme});
    await context.route('**/*',async route => {
      const url = new URL(route.request().url());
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
        await route.fulfill({ json:data });
      } catch (error) { await route.fulfill({status:400,json:{message:error.message,code:error.code}}); }
    });
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(origin+'/');
    return { page,context,errors };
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
  if(outputs) await a.page.screenshot({path:join(outputs,'powiadomienia-dark.png')});
  for (const [theme,viewport,label] of [
    ['light',{width:1440,height:960},'light'],['light',{width:390,height:844},'mobile']
  ]) {
    const fixture = await open(phone,theme,viewport);
    await expectInbox(fixture.page,4);
    if(outputs) await fixture.page.screenshot({path:join(outputs,'powiadomienia-'+label+'.png')});
    assert.deepEqual(fixture.errors,[]);
    await fixture.context.close();
  }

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
});
