const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { readFile } = require('node:fs/promises');
const { createServer } = require('node:http');
const { extname, join } = require('node:path');
const { test } = require('node:test');
const { chromium, firefox } = require('playwright');

const root = join(__dirname, '..');
const previous = process.env.F1_PREVIOUS_SHA || 'f64b17faf04aad6149fc924286890582e4f4fe0a';
const previousCache = process.env.F1_PREVIOUS_CACHE || 'goleszan19-shell-v13-11-0-f1-ui10-r5-guide-state';
const artifactRoot = process.env.F1_ARTIFACT_ROOT || root;
const mime = {'.html':'text/html', '.css':'text/css', '.js':'text/javascript', '.json':'application/json'};
const registration = 'local-ui10-test-device';

const engine = process.env.G19_BROWSER === 'firefox' ? firefox : chromium;

test('Accepted UI10-r5 to F1 FINAL on one origin activates the new shell and retains local registration', async t => {
  let serveUi10 = false;
  const missing = [];
  const server = createServer(async (request, response) => {
    const { pathname } = new URL(request.url, 'http://localhost');
    const file = pathname === '/administracja/' && request.headers.accept?.includes('text/html')
      ? 'index.html' : pathname.slice(1) || 'index.html';
    const rpc = pathname.split('/').at(-1);
    if (pathname.startsWith('/rest/v1/rpc/')) {
      const results = {
        g19_rooms: [],
        g19_missed_duties: [],
        g19_public_announcements: [],
        g19_my_devices: [{current:true,kind:'phone'}],
        g19_chat_capabilities: {privateChat:false},
        g19_read: {room:1,version:1,deviceCount:1,messages:[]},
        g19_notifications: {items:[],unread:0}
      };
      response.writeHead(200, {'Content-Type':'application/json'});
      return response.end(JSON.stringify(results[rpc] ?? {}));
    }
    try {
      const contents = file === 'dyskusje/config.js'
        ? 'window.goleszanDiscussionsConfig={url:"https://fixture.supabase.co",publishableKey:"sb_publishable_fixture"};'
        : serveUi10 ? await readFile(join(artifactRoot, file))
          : execFileSync('git', ['show', previous + ':' + file], {cwd:root, stdio:['ignore','pipe','ignore']});
      response.writeHead(200, {'Content-Type':mime[extname(file)] || 'application/octet-stream','Cache-Control':'no-store'});
      response.end(contents);
    } catch {
      missing.push(file);
      response.writeHead(404).end();
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => { server.closeAllConnections(); server.close(resolve); }));
  const browser = await engine.launch({executablePath:engine === chromium ? process.env.CHROME_PATH : undefined});
  t.after(() => browser.close());
  const context = await browser.newContext();
  await context.addInitScript(() => {
    // The subscription is a fake browser API value. No push endpoint is contacted.
    if ('PushManager' in window) {
      PushManager.prototype.getSubscription = async () => JSON.parse(localStorage.getItem('test-push-subscription'));
    }
    const fetchOriginal = window.fetch.bind(window);
    window.fetch = (address, options) => {
      const url = new URL(address, location.href);
      return fetchOriginal(url.hostname === 'fixture.supabase.co' ? url.pathname : address, options);
    };
  });
  const page = await context.newPage();
  const origin = 'http://127.0.0.1:' + server.address().port;
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.goto(origin + '/');
  const activeCache = name => page.waitForFunction(async cacheName =>
    navigator.serviceWorker.controller?.state === 'activated' &&
    JSON.stringify((await caches.keys()).filter(key => key.startsWith('goleszan19-shell-'))) === JSON.stringify([cacheName]), name);
  await activeCache(previousCache);
  await page.evaluate(async value => {
    localStorage.setItem('goleszan19-discussion-device', value);
    localStorage.setItem('cleaning-room', '1');
    localStorage.setItem('cleaning-theme', 'light');
    localStorage.setItem('goleszan19-guide-supplies-v1', '{}');
    localStorage.setItem('test-push-subscription', JSON.stringify({endpoint:'https://fixture.invalid/push'}));
    await (await caches.open('unrelated-fixture-cache')).put('/keep', new Response('sentinel'));
  }, registration);
  serveUi10 = true;
  await page.evaluate(async () => (await navigator.serviceWorker.ready).update().then(() => undefined));
  await activeCache('goleszan19-shell-v13-11-0-f1-final-r1-ui03-r2');
  const calendarRequests = [];
  page.on('request', request => {
    const url = new URL(request.url());
    if (url.pathname.endsWith('/kalendarz/kalendarz.js')) calendarRequests.push(url.pathname);
  });
  await page.goto(origin + '/administracja/?warm=1#dyskusje', {waitUntil:'commit'});
  await page.waitForURL(origin + '/?warm=1#dyskusje', {waitUntil:'load'});
  assert.deepEqual(calendarRequests, ['/kalendarz/kalendarz.js']);
  await page.locator('#discussion-room').waitFor();
  assert.equal(await page.locator('#discussion-room').textContent(), 'Pokój nr 1');
  assert.deepEqual(await page.evaluate(() => [
    localStorage.getItem('goleszan19-discussion-device'), localStorage.getItem('cleaning-room'),
    localStorage.getItem('cleaning-theme'), localStorage.getItem('goleszan19-guide-supplies-v1')
  ]), [registration, '1', 'light', '{}']);
  assert.equal(await page.evaluate(async () => {
    const cache = await caches.open('goleszan19-shell-v13-11-0-f1-final-r1-ui03-r2');
    return Boolean(await cache.match('./dyskusje/ui-components.js?v=ui10-r5-replies')) &&
      !await cache.match('./dyskusje/dyskusje.css?v=ui9');
  }), true);
  assert.deepEqual(await page.evaluate(async () => ({
    unrelated: await (await (await caches.open('unrelated-fixture-cache')).match('/keep')).text(),
    subscription: (await (await navigator.serviceWorker.ready).pushManager.getSubscription()).endpoint
  })), {unrelated:'sentinel',subscription:'https://fixture.invalid/push'});
  await context.setOffline(true);
  await page.evaluate(() => { location.hash = 'harmonogram'; });
  await page.waitForURL(origin + '/?warm=1#harmonogram');
  const offlineReload = await page.reload();
  assert.equal(offlineReload.status(), 200);
  await page.locator('#calendar-days .calendar-day').first().waitFor();
  await page.evaluate(() => { location.hash = 'poradnik'; });
  await page.waitForURL(origin + '/?warm=1#poradnik');
  await page.locator('#poradnik-view h1').waitFor();
  await context.setOffline(false);
  assert.equal(await page.evaluate(async () => (await fetch('./announcements.json', {cache:'no-store'})).status), 200);
  assert.deepEqual(missing, []);
  assert.deepEqual(errors, []);
});
