const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { readFile, mkdir } = require('node:fs/promises');
const { createServer } = require('node:http');
const { resolve, extname, join } = require('node:path');
const { test } = require('node:test');
const { chromium } = require('playwright');

test('NOTIF inbox: pagination, unavailable snapshot and status presentation', async t => {
  const { setupPrivateDatabase } = await import('./helpers/private-database.mjs');
  const { db, rpc, token, pair, freeRate, send } = await setupPrivateDatabase(t);
  const migration = resolve(__dirname, '../supabase/migrations/202612040001_notif01.sql');
  await db.exec(await readFile(migration, 'utf8'));
  const phone = await pair(token[1], 1);
  const root = process.env.G19_TEST_DIST || resolve(__dirname, '..');
  const server = createServer(async (req, res) => {
    const url = new URL(req.url, 'http://localhost');
    const name = url.pathname.slice(1) || 'index.html';
    const distribution = req.headers.cookie?.includes('fixture_version=legacy') ? process.env.G19_LEGACY_DIST : root;
    try {
      const fixtureConfig = 'window.goleszanDiscussionsConfig={url:"https://localnotif.supabase.co",publishableKey:"sb_publishable_testing"};';
      const mime = { '.js':'application/javascript', '.css':'text/css', '.html':'text/html', '.json':'application/json',
        '.svg':'image/svg+xml', '.png':'image/png', '.webp':'image/webp' };
      const bytes = name === 'dyskusje/config.js' ? fixtureConfig : await readFile(join(distribution,name));
      res.writeHead(200, { 'Content-Type': mime[extname(name)] || 'application/octet-stream' }).end(bytes);
    } catch { res.writeHead(404).end(); }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => {server.closeAllConnections();server.close(resolve);}));
  const origin = 'http://127.0.0.1:' + server.address().port;
  const output=process.env.G19_DIAGNOSTICS;
  if(output) await mkdir(output,{recursive:true});
  const theme = process.env.G19_NOTIF_THEME || 'light';
  const captureViewport = process.env.G19_NOTIF_WIDE === '1' ? {width:1440,height:960} : {width:320,height:680};
  const visuals = {
    'cold-offline': ['wifi-off','center'], 'stale-offline': ['wifi-off','banner'],
    'backend-unavailable': ['cloud-off','center'], loading: ['loading','center'],
    'confirmed-empty': ['bell-off','center']
  };
  async function capture(page,name) {
    if (!visuals[name]) return;
    const [icon,layout] = visuals[name];
    const panel = page.locator('#notification-panel');
    const region = panel.locator(name === 'confirmed-empty' ? '#notification-empty .empty-state' : '#notification-status');
    assert.equal(await region.locator('use').getAttribute('href'),'#g19-'+icon+'-icon');
    const box = await region.boundingBox();
    const glyph = await region.locator('svg').boundingBox();
    assert.ok(box && glyph, name);
    if (layout === 'center') {
      assert.ok(Math.abs((box.x+box.width/2)-(glyph.x+glyph.width/2))<1,name);
    } else {
      assert.equal(await region.getAttribute('data-layout'),'banner');
      assert.ok(box.y+box.height<=(await panel.locator('#notification-list').boundingBox()).y,name);
    }
    assert.ok(await panel.evaluate(node=>node.scrollWidth<=node.clientWidth),name);
    if (name==='loading') {
      assert.equal(await region.locator('svg').evaluate(node=>getComputedStyle(node).animationName),'notification-spin');
      await page.emulateMedia({reducedMotion:'reduce'});
      assert.equal(await region.locator('svg').evaluate(node=>getComputedStyle(node).animationName),'none');
      await page.emulateMedia({reducedMotion:'no-preference'});
    }
    if(output) await panel.screenshot({path:join(output,name+'-'+theme+'.png')});
  }
  const browser = await chromium.launch({executablePath:process.env.CHROME_PATH, args:['--no-sandbox']});
  t.after(() => browser.close());

  await freeRate();
  await rpc('send',[token[2],randomUUID(),'Pierwsza wiadomość ogólna do wszystkich mieszkańców']);
  await send(token[2],1,'Dobrze, rozumiem.');
  await send(token[3],1,'Czy możemy zamienić termin dyżuru?');
  await send(token[4],1,'Dziękuję za odpowiedź!');
  const open = async (credential, theme, viewport, legacy = false, serviceWorkers = 'block') => {
    const context = await browser.newContext({viewport,serviceWorkers});
    let offline = false;
    let backendUnavailable = false;
    if(legacy) await context.addCookies([{name:'fixture_version',value:'legacy',url:origin}]);
    await context.addInitScript(({credential,theme}) => {
      if (!localStorage.getItem('goleszan19-discussion-device')) localStorage.setItem('goleszan19-discussion-device',credential);
      localStorage.setItem('cleaning-theme',theme);
    },{credential,theme});
    await context.route('**/*',async route => {
      const url = new URL(route.request().url());
      if (offline) return route.abort('internetdisconnected');
      if (url.origin === origin) return route.continue();
      if (url.origin !== 'https://localnotif.supabase.co' || !url.pathname.startsWith('/rest/v1/rpc/g19_')) return route.abort();
      if (backendUnavailable) return route.abort('failed');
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
    const dialogs = [];
    page.on('pageerror', error => errors.push(error.message));
    page.on('dialog', async dialog => { dialogs.push(dialog.message()); await dialog.dismiss(); });
    await page.goto(origin+'/');
    return { page,context,errors,dialogs,disableBackend:()=>{backendUnavailable=true;},enableBackend:()=>{backendUnavailable=false;},disableNetwork:async()=>{
      offline=true;
      await context.setOffline(true);
    } };
  };

  const width={width:320,height:680};
  const old=await open(token[1],'dark',width,true);
  const oldKey='goleszan19-chat-visited:https://localnotif.supabase.co:'+token[1];
  await old.page.waitForFunction(key=>Boolean(localStorage.getItem(key)),oldKey);
  const legacyCursor=await old.page.evaluate(key=>localStorage.getItem(key),oldKey);
  assert.match(legacyCursor,/^[1-9][0-9]*$/);
  assert.equal(await old.page.evaluate(()=>location.hash),'');
  assert.equal((await rpc('chat_navigation_count',[token[1],legacyCursor])).unread,0);
  assert.equal((await rpc('notification_view_v3',[phone])).chatUnread,4);
  t.diagnostic('Real UI-08-r4 first open on home advanced the browser-local cursor without opening general chat.');
  await old.context.close();

  const device=(await db.query('select id from g19_private.devices where token_hash=g19_private.token_hash($1)',[token[1]])).rows[0].id;
  await db.query(`insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at)
    select $1,'duties','visual:'||i,'Local fixture '||i,'opis','#calendar-title',now()-i*interval '1 second'
    from generate_series(1,63) g(i)`,[device]);
  const mobile=await open(token[1],theme,captureViewport,false,'allow');
  const page=mobile.page;
  await page.waitForFunction(()=>navigator.serviceWorker.controller?.state==='activated');
  await page.locator('#notification-open').click();
  await page.waitForFunction(()=>document.querySelectorAll('#notification-list li').length===54);
  assert.equal(await page.locator('#notification-count').textContent(),'67');
  const scroll=await page.locator('#notification-list').evaluate(list=>{
    list.scrollTop=list.scrollHeight;
    const rect=list.getBoundingClientRect();
    const last=list.lastElementChild.getBoundingClientRect();
    return {top:list.scrollTop,lastVisible:last.bottom<=rect.bottom+1,noHorizontal:list.scrollWidth===list.clientWidth,
      firstOmitted:!list.textContent.includes('Local fixture 51')};
  });
  assert.ok(scroll.top>0 && scroll.lastVisible && scroll.noHorizontal && scroll.firstOmitted,JSON.stringify(scroll));
  const firstIds=await page.locator('#notification-list li').evaluateAll(rows=>rows.map(row=>row.dataset.notificationId));
  await db.query(`insert into g19_private.notification_inbox(device_id,category,event_key,title,description,target,created_at)
    values ($1,'duties','visual:new','New fixture','opis','#calendar-title',now()+interval '1 second')`,[device]);
  await page.locator('#notification-more').click();
  await page.waitForFunction(()=>document.querySelectorAll('#notification-list li').length===68);
  const expanded=await page.locator('#notification-list li').evaluateAll(rows=>rows.map(row=>row.dataset.notificationId));
  assert.equal(new Set(expanded).size,68);
  assert.ok(firstIds.every(id=>expanded.includes(id)));
  assert.equal(await page.locator('#notification-count').textContent(),'68');
  await page.locator('#notification-list').evaluate(list=>{list.scrollTop=list.scrollHeight;});
  assert.equal(await page.locator('#notification-list li').last().locator('strong').textContent(),'Local fixture 63');
  assert.equal(await page.locator('#notification-more').isVisible(),false);
  await capture(page,'long-list-320');
  await page.locator('#notification-read-all').click();
  await page.locator('#notification-read-all').waitFor({state:'hidden'});
  assert.equal(await page.locator('#notification-list li').count(),68);
  assert.equal(await page.locator('#notification-list a[data-unread]').count(),0);
  t.diagnostic(captureViewport.width+'px: 54 initial entries, 68 after expanding during insertion, no missing IDs, no duplicates, all acknowledged.');

  await mobile.disableNetwork();
  assert.equal(await page.locator('.notification-message-count').count(),4);
  const fresh=await mobile.context.newPage();
  const response=await fresh.goto(origin+'/');
  assert.equal(response.status(),200);
  assert.equal(response.fromServiceWorker(),true);
  await fresh.locator('#notification-open').click();
  assert.equal(await fresh.evaluate(()=>navigator.onLine),false);
  await fresh.locator('#notification-status').getByText('Powiadomienia są niedostępne.',{exact:true}).waitFor();
  assert.equal(await fresh.locator('#notification-empty').isVisible(),false);
  assert.equal(await fresh.locator('#chat-open').getAttribute('aria-label'),'Dyskusje');
  assert.equal(await fresh.locator('#notification-count').isVisible(),false);
  await capture(fresh,'cold-offline');
  await page.locator('#notification-status').getByText(/mogą być nieaktualne/).waitFor();
  await mobile.context.close();
  const stale=await open(phone,theme,captureViewport);
  await stale.page.locator('#notification-open').click();
  await stale.page.locator('.notification-message-count').nth(3).waitFor();
  await stale.disableNetwork();
  await stale.page.locator('#notification-status').getByText(/mogą być nieaktualne/).waitFor();
  await capture(stale.page,'stale-offline');
  await stale.context.close();

  const unavailable=await open(token[1],theme,captureViewport);
  unavailable.disableBackend();
  const disconnected=await unavailable.context.newPage();
  await disconnected.goto(origin+'/');
  await disconnected.locator('#notification-open').click();
  assert.equal(await disconnected.evaluate(()=>navigator.onLine),true);
  await disconnected.locator('#notification-status').getByText('Nie można pobrać powiadomień.').waitFor();
  assert.equal(await disconnected.locator('#notification-empty').isVisible(),false);
  await capture(disconnected,'backend-unavailable');
  unavailable.enableBackend();
  let releaseCapability;
  const waitForCapture = new Promise(resolve=>{ releaseCapability=resolve; });
  await unavailable.context.route('**/rest/v1/rpc/g19_chat_capabilities',async route=>{
    await waitForCapture;
    await route.fallback();
  },{times:1});
  const loading=await unavailable.context.newPage();
  try {
    await loading.goto(origin+'/');
    await loading.locator('#notification-open').click();
    await loading.locator('#notification-status').getByText('Wczytywanie powiadomień…').waitFor();
    assert.equal(await loading.locator('#notification-empty').isVisible(),false);
    await capture(loading,'loading');
  } finally { releaseCapability(); }
  await loading.close();
  await disconnected.evaluate(()=>window.dispatchEvent(new Event('online')));
  await disconnected.waitForFunction(()=>document.querySelectorAll('#notification-list li').length===54);
  assert.equal(await disconnected.locator('#notification-status').isVisible(),false);
  const empty=await open(token[3],theme,captureViewport);
  const other=await empty.context.newPage();
  await db.query(`update g19_private.devices set created_at=now()+interval '1 day' where token_hash=g19_private.token_hash($1)`,[token[3]]);
  await other.goto(origin+'/');
  await other.locator('#notification-open').click();
  await other.locator('#notification-empty').getByText('Brak powiadomień',{exact:true}).waitFor();
  await capture(other,'confirmed-empty');
  await empty.context.close();
  t.diagnostic('Cold offline, stale offline, backend failure, recovery and confirmed empty checked.');
  await unavailable.context.close();
  assert.deepEqual(mobile.errors,[]);
  assert.deepEqual(unavailable.errors,[]);
});
