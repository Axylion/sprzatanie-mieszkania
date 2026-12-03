// Run: npm install --no-save playwright && node --test tests/announcements.test.cjs
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { chromium } = require('playwright');
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const artifactRoot = process.env.F1_ARTIFACT_ROOT || root;
async function setTheme(page, theme) {
  await page.locator('#theme-toggle').click();
  await page.locator('#theme-menu label:has(input[value="' + theme + '"])').click();
}

const mimeTypes = {
  '.js': 'text/javascript',
  '.css': 'text/css',
  '.json': 'application/json',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.webp': 'image/webp'
};
const publicRpc = '/rest/v1/rpc/g19_public_announcements';
const testConfig = 'window.goleszanDiscussionsConfig = {url:location.origin,publishableKey:"sb_publishable_testing"};';
const announcement = (id, body, extra = {}) => ({
  id, title: 'Informacja ' + id, body, publishedAt: '2026-01-01T12:00:00Z', ...extra
});

test('Accepted UI10-r5 to F1 FINAL update under the GitHub Pages subpath', async t => {
  const previous = 'f64b17faf04aad6149fc924286890582e4f4fe0a';
  const previousCache = 'goleszan19-shell-v13-11-0-f1-ui10-r5-guide-state';
  const currentCache = 'goleszan19-shell-v13-11-0-f1-final-r1-ui05-fix01';
  const privateScript = './dyskusje/private-chat.js?v=ui10-r5-replies';
  let legacy = true;
  const prefix = '/sprzatanie-mieszkania/';
  const server = http.createServer((req, res) => {
    const pathname = new URL(req.url, 'http://localhost').pathname;
    if (pathname === publicRpc) {
      res.setHeader('Content-Type','application/json');
      return res.end(JSON.stringify([{
        ...announcement('postgres-microseconds','Dłuższa informacja o pracach. '.repeat(20)),
        publishedAt:'2026-11-15T23:03:38.627737+00:00',
        expiresAt:'2026-12-15T23:03:38.627737+00:00',
        version:1
      }, announcement('expired','Archiwalny tekst',{
        publishedAt:'2026-11-13T11:00:00.50001+00:00', expiresAt:'2026-11-16T07:00:00.123456+00:00'
      })]));
    }
    if ([prefix + 'dyskusje/config.js', '/dyskusje/config.js'].includes(pathname)) {
      res.setHeader('Content-Type','text/javascript');
      return res.end(testConfig);
    }
    const name = pathname.slice(pathname.startsWith(prefix) ? prefix.length : 1) || 'index.html';
    const target = path.join(legacy ? root : artifactRoot, name);
    if (!fs.statSync(target, {throwIfNoEntry:false})?.isFile()) {
      res.setHeader('Content-Type', 'text/html');
      return res.end(fs.readFileSync(path.join(artifactRoot, 'index.html')));
    }
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('Content-Type', mimeTypes[path.extname(name)] || 'text/html');
    res.end(legacy
      ? execFileSync('git', ['show', previous + ':' + name], {cwd:root})
      : fs.readFileSync(target));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const browser = await chromium.launch({headless:true, ...(process.env.CHROME_PATH ? {executablePath:process.env.CHROME_PATH} : {}), args:['--no-sandbox']});
  t.after(async () => { await browser.close(); server.closeAllConnections(); server.close(); });
  const context = await browser.newContext({viewport:{width:390,height:750}});
  const routeProblems = [];
  legacy = false;
  // Capture requests from the navigation start, before the canonical document loads.
  for (const mount of ['/', prefix]) {
    for (const route of ['administracja', 'dyskusje', 'poradnik', 'harmonogram', 'calendar-title']) {
      const clean = await browser.newContext({serviceWorkers:'block'});
      try {
        const first = await clean.newPage();
        const base = `http://127.0.0.1:${server.address().port}${mount}`;
        const misplaced = [], errors = [];
        first.on('request', request => {
          const pathname = new URL(request.url()).pathname;
          if (pathname.startsWith(mount + route + '/') &&
              ['stylesheet','script','image','manifest'].includes(request.resourceType()) &&
              !fs.statSync(path.join(root, pathname.slice(mount.length)), {throwIfNoEntry:false})?.isFile()) {
            misplaced.push(request.url());
          }
        });
        first.on('console', entry => { if (entry.type() === 'error' && entry.text().includes('MIME type')) errors.push(entry.text()); });
        const hash = route === 'administracja' ? '#dyskusje' : '#' + route;
        await first.goto(base + route + '/?utm_source=chatgpt.com' + (route === 'administracja' ? hash : ''));
        await first.waitForURL(base + '?utm_source=chatgpt.com' + (route === 'calendar-title' ? '' : hash), {waitUntil:'load'});
        assert.deepEqual(await first.locator('head > link[rel=stylesheet]').evaluateAll(links =>
          links.map(link => [new URL(link.href).pathname, Boolean(link.sheet?.cssRules.length)]).sort()),
        ['dyskusje/dyskusje.css', 'kalendarz/kalendarz.css', 'poradnik/poradnik.css'].map(file => [mount + file, true]));
        assert.equal(await first.evaluate(() => Boolean(window.g19AnnouncementContent)), true);
        routeProblems.push(...misplaced, ...errors);
      } finally { await clean.close(); }
    }

  }
  await t.test('Canonical redirects do not request assets from intermediate paths', () => {
    assert.deepEqual(routeProblems, []);
  });
  legacy = true;
  const page = await context.newPage();
  await page.clock.install({time:new Date('2026-11-16T08:00:00Z')});
  try {
    await page.goto(`http://127.0.0.1:${server.address().port}${prefix}`);
    await page.evaluate(() => navigator.serviceWorker.ready);
    await page.waitForFunction(() => navigator.serviceWorker.controller);
    await page.evaluate(async (cacheName) => {
      const cache = await caches.open(cacheName);
      await cache.put('./announcements.json', new Response('[{"stale":true}]'));
      localStorage.setItem('goleszan19-hidden-announcements-v1', JSON.stringify([JSON.stringify(['old-hidden', 1])]));
      localStorage.removeItem('goleszan19-hidden-announcements-v2');
    }, previousCache);
    assert.equal(await page.evaluate(async ({ previousCache, privateScript }) =>
      Boolean(await (await caches.open(previousCache)).match(new URL(privateScript,location.href).href)),
    { previousCache, privateScript }), true);
    legacy = false;
    await page.evaluate(async () => (await navigator.serviceWorker.getRegistration()).update());
    // Cache Storage is asynchronous. Poll its resolved result and activation,
    // rather than treating an async predicate's pending Promise as readiness.
    const deadline = Date.now() + 10000;
    let cacheState;
    do {
      cacheState = await page.evaluate(async ({ currentCache, previousCache, privateScript }) => {
        const registration = await navigator.serviceWorker.getRegistration();
        const keys = await caches.keys();
        const hasShell = keys.includes(currentCache);
        const hasPrivate = hasShell && Boolean(await (await caches.open(currentCache)).match(new URL(privateScript,location.href).href));
        return {ready:hasPrivate && !keys.includes(previousCache) && registration.active?.state === 'activated' && !registration.installing && !registration.waiting,hasPrivate};
      }, { currentCache, previousCache, privateScript });
      if (cacheState.ready) break;
      await new Promise(resolve => setTimeout(resolve,50));
    } while (Date.now() < deadline);
    assert.equal(cacheState.ready,true,JSON.stringify(cacheState));
    await page.reload({waitUntil:"domcontentloaded"});
    await page.waitForFunction(() => document.querySelector('.announcement-toggle')?.hidden === false);
    assert.equal(await page.locator('#ogloszenie-postgres-microseconds').count(),1);
    await page.waitForFunction(() => JSON.parse(localStorage.getItem('goleszan19-hidden-announcements-v2'))?.includes('old-hidden'));
    assert.equal(await page.locator('#ogloszenie-expired').count(),0);
    assert.equal(await page.evaluate(() => parseAnnouncementDate('2026-11-15T23:03:38.627737+00:00')),
      Date.parse('2026-11-15T23:03:38.627Z'));
    assert.deepEqual(await page.evaluate(async () => (await fetch('./announcements.json')).json()), JSON.parse(fs.readFileSync(path.join(root,'announcements.json'),'utf8')));
    const appUrl = `http://127.0.0.1:${server.address().port}${prefix}`;
    await page.goto(appUrl + '#calendar-title');
    await page.waitForFunction(() => {
      const target = document.getElementById('calendar-title').getBoundingClientRect();
      return !location.hash && scrollY > 0 && target.top >= 0 && target.bottom <= innerHeight;
    });
    const announcementId = await page.locator('.announcement-entry').first().getAttribute('id');
    await page.goto(appUrl + '#' + announcementId);
    await page.waitForFunction(id => {
      const target = document.getElementById(id)?.getBoundingClientRect();
      return !location.hash && target && target.top >= 0 && target.top < innerHeight;
    }, announcementId);
    const mimeErrors = [];
    page.on('console', entry => { if (entry.type() === 'error' && entry.text().includes('MIME type')) mimeErrors.push(entry.text()); });
    for (const width of [390, 1280]) {
      await page.setViewportSize({width,height:850});
      // The intermediate HTML redirects synchronously; wait for the actual route below,
      // rather than a load event from the document being discarded.
      await page.goto(appUrl + 'administracja/?utm_source=chatgpt.com#dyskusje', {waitUntil:'commit'});
      await page.waitForURL(appUrl + '?utm_source=chatgpt.com#dyskusje');
      await page.locator('#discussion-view').waitFor();
      for (const [route, selector] of [
        ['administracja', '#admin-view'],
        ['dyskusje', '#discussion-view'],
        ['poradnik', '#poradnik-view'],
        ['harmonogram', '#harmonogram']
      ]) {
        await page.goto(appUrl + route + '/?check=1', {waitUntil:'commit'});
        await page.waitForURL(appUrl + '?check=1#' + route);
        await page.locator(selector).waitFor();
        assert.equal(await page.locator('.brand-icon svg').evaluate(icon=>icon.getBoundingClientRect().width),25);
        assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth <= innerWidth));
        assert.equal(await page.evaluate(()=>[...document.querySelectorAll('link[rel=stylesheet]')].every(link=>link.sheet?.cssRules.length > 0)),true);
      }
      assert.deepEqual(await page.locator('.dashboard-links svg').evaluateAll(icons=>icons.map(icon=>icon.getBoundingClientRect().width)),[24]);
      assert.equal(await page.locator('#calendar-days').evaluate(element=>getComputedStyle(element).display),'grid');
    }
    const shadow = locator => locator.evaluate(element => getComputedStyle(element).boxShadow);
    async function checkTextLink(selector) {
      const link = page.locator(selector).first();
      await link.hover();
      assert.equal(await shadow(link), 'none', selector);
      assert.match(await link.evaluate(element => getComputedStyle(element).textDecorationLine), /underline/);
      await page.keyboard.press('Tab');
      await link.focus();
      assert.equal(await link.evaluate(element => element.matches(':focus-visible')), true, selector);
      assert.notEqual(await link.evaluate(element => getComputedStyle(element).outlineStyle), 'none', selector);
    }
    async function checkControl(selector) {
      const control = page.locator(selector).first();
      await page.mouse.move(0,0);
      const before = await shadow(control);
      await control.hover();
      if (await page.evaluate(()=>innerWidth>=760 && document.documentElement.dataset.theme==='dark')) {
        assert.equal(await shadow(control), 'none', selector);
        assert.equal(await control.evaluate(el=>getComputedStyle(el).filter), 'brightness(1.08)', selector);
      } else assert.notEqual(await shadow(control), before, selector);
    }
    for (const width of [390,1280]) {
      await page.setViewportSize({width,height:850});
      for (const theme of ['light','dark']) {
        await page.goto(appUrl + '#harmonogram');
        await setTheme(page, theme);
        await checkControl('.brand-icon');
        await checkControl('#theme-toggle');
        await checkControl('.dashboard-links .guide-entry');
        assert.equal(await page.locator('#calendar-days [aria-pressed]').count(), 0);
        const calendarDetails = page.locator('#calendar-days button.calendar-day');
        assert.equal(await calendarDetails.count(), 2);
        for (const button of await calendarDetails.all()) {
          assert.ok(await button.getAttribute('data-details'));
          assert.ok(await button.getAttribute('aria-label'));
        }
        await checkTextLink('footer #admin-link');
        await page.goto(appUrl + '#dyskusje');
        await checkTextLink('#discussion-view .guide-home-link');
        await page.goto(appUrl + '#poradnik');
        await checkTextLink('#poradnik-view .guide-home-link');
        await checkControl('#poradnik-view .guide-categories a[aria-current]');
        await page.goto(appUrl + '#administracja');
        await checkTextLink('#admin-view .guide-home-link');
      }
    }
    await page.goto(appUrl + '#harmonogram');
    assert.deepEqual(mimeErrors, []);
    await page.locator('.announcement-entry').first().waitFor();
    await page.locator('.announcement-dismiss').click();
    await page.reload({waitUntil:"domcontentloaded"});
    assert.equal(await page.locator('#announcements-card').isVisible(), false);
    await context.setOffline(true);
    await page.goto(appUrl + 'administracja/#harmonogram');
    await page.waitForURL(appUrl + '#harmonogram');
    await page.reload({waitUntil:"domcontentloaded"});
    await page.waitForFunction(() => document.querySelectorAll('#calendar-days .calendar-day').length >= 28);
    assert.equal(await page.locator('#announcements-card').isVisible(), false);
    assert.equal(await page.locator('#announcements-restore').count(), 0);
    // Room enrollment requires a confirmed backend result. An offline visit
    // must not manufacture a registration.
    assert.equal(await page.evaluate(() => localStorage.getItem('goleszan19-discussion-device')), null);
    assert.equal(await page.locator('#room-setup').isVisible(), false);
    await context.setOffline(false);
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await page.locator('#announcements-open').click();
    await page.locator('#hidden-announcements-list button').first().click();
    assert.equal(await page.locator('.announcement-entry').count(), 1);
  } finally {
    await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
});

test('F1 PWA relaunch loads the new interface and retains local resident data', {timeout:45000}, async () => {
  const previousCache = 'goleszan19-shell-v13-11-0-f1-ui9';
  const currentCache = 'goleszan19-shell-v13-11-0-f1-final-r1-ui05-fix01';
  const currentDiscussionScript = './dyskusje/dyskusje.js?v=ui10-r5-guide-state';
  const previousDiscussionScript = './dyskusje/dyskusje.js?v=ui9';
  const localData = {
    'cleaning-theme': 'dark',
    'cleaning-room': '1',
    'goleszan19-hidden-announcements-v2': '["previously-hidden"]',
    'goleszan19-public-notifications-read': '{"previously-read":true}',
    'goleszan19-guide-supplies-v1': '["glass","microfiber"]'
  };
  // Set F1_PREVIOUS_ROOT to serve an unpacked previous release verbatim.
  const previousRoot = process.env.F1_PREVIOUS_ROOT;
  let previous = true;
  const server = http.createServer((req, res) => {
    const name = new URL(req.url, 'http://localhost').pathname.slice(1) || 'index.html';
    const target = path.join(previous && previousRoot ? previousRoot : root, name);
    if (!fs.statSync(target, {throwIfNoEntry:false})?.isFile()) {
      res.writeHead(404).end();
      return;
    }
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('Content-Type', name.endsWith('.webmanifest') ? 'application/manifest+json' : mimeTypes[path.extname(name)] || 'text/html');
    const contents = fs.readFileSync(target);
    res.end(previous && !previousRoot && ['index.html', 'sw.js'].includes(name)
      ? contents.toString().replace(currentCache, previousCache).replace(currentDiscussionScript, previousDiscussionScript)
      : contents);
  });
  let browser;
  try {
    await new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(0, '127.0.0.1', resolve);
    });
    browser = await chromium.launch({headless:true, ...(process.env.CHROME_PATH ? {executablePath:process.env.CHROME_PATH} : {}), args:['--no-sandbox']});
    const context = await browser.newContext();
    // This regression exercises client storage and SW lifecycle without any backend calls.
    await context.route('https://**/*', route => route.abort());
    const origin = `http://127.0.0.1:${server.address().port}/`;
    const installed = await context.newPage();
    await installed.goto(origin);
    await installed.waitForFunction(() => navigator.serviceWorker.controller);
    assert.ok(await installed.evaluate(async ([cache, script]) =>
      Boolean(await (await caches.open(cache)).match(script)), [previousCache, previousDiscussionScript]));
    await installed.evaluate(data => {
      for (const [key, value] of Object.entries(data)) localStorage.setItem(key, value);
      localStorage.setItem('goleszan19-installed', 'true');
    }, localData);
    previous = false;
    await installed.evaluate(async () => {
      const registration = await navigator.serviceWorker.ready;
      const changed = new Promise(resolve => navigator.serviceWorker.addEventListener('controllerchange', resolve, {once:true}));
      await registration.update();
      await changed;
    });
    await installed.close();

    const relaunched = await context.newPage();
    await relaunched.goto(origin);
    await relaunched.waitForFunction(() => navigator.serviceWorker.controller?.state === 'activated');
    assert.ok(await relaunched.evaluate(async ([cache, oldCache, script]) => {
      const keys = await caches.keys();
      return keys.includes(cache) && !keys.includes(oldCache) && Boolean(await (await caches.open(cache)).match(script));
    }, [currentCache, previousCache, currentDiscussionScript]));
    assert.equal(await relaunched.locator(`script[src="${currentDiscussionScript}"]`).count(), 1);
    assert.deepEqual(await relaunched.evaluate(keys => Object.fromEntries(keys.map(key => [key, localStorage.getItem(key)])),
      Object.keys(localData)), localData);
    await relaunched.getByRole('link', {name: /Poradnik sprzątania/}).click();
    assert.equal(await relaunched.locator('.guide-checklist input:checked').count(), 2);
    await relaunched.getByRole('link', {name: '← Harmonogram'}).click();
    await context.setOffline(true);
    await relaunched.reload();
    assert.equal(await relaunched.getByText('Harmonogram sprzątania', {exact:true}).first().isVisible(), true);
  } finally {
    await browser?.close();
    if (server.listening) await new Promise(resolve => server.close(resolve));
  }
});
const long = 'Pierwszy wiersz\nDrugi wiersz\nTrzeci wiersz\nCzwarty wiersz\nPiąty wiersz';

test('mobile announcements, refresh, themes and offline PWA', async () => {
  let data = [], requests = [], fail = false;
  const server = http.createServer((req, res) => {
    const file = new URL(req.url, 'http://localhost').pathname;
    if (file === '/dyskusje/config.js') {
      res.setHeader('Content-Type','text/javascript');
      return res.end(testConfig);
    }
    if (file === publicRpc) {
      requests.push(req.headers);
      res.writeHead(fail ? 503 : 200, {'Content-Type':'application/json', 'Cache-Control':'public, max-age=86400'});
      return res.end(JSON.stringify(data));
    }
    const target = path.join(root, file === '/' ? 'index.html' : file);
    if (!fs.existsSync(target)) { res.writeHead(404); return res.end(); }
    res.setHeader('Content-Type', mimeTypes[path.extname(file)] || 'text/html');
    res.end(fs.readFileSync(target));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const browser = await chromium.launch({headless:true, ...(process.env.CHROME_PATH ? {executablePath:process.env.CHROME_PATH} : {}), args:['--no-sandbox']});
  const context = await browser.newContext();
  const page = await context.newPage();
  await page.clock.install({time:new Date('2026-11-04T12:00:00Z')});
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  const url = `http://127.0.0.1:${server.address().port}/`;
  try {
    await page.goto(url);
    await page.waitForFunction(() => document.querySelectorAll('#calendar-days .calendar-day').length >= 28);
    assert.equal(await page.locator('#announcements-card').isVisible(), false);
    assert.deepEqual(await page.evaluate(() => [roomFor(BASE),roomFor(BASE + WEEK),roomFor(BASE + 2*WEEK),roomFor(BASE - WEEK),roomFor(Date.UTC(2027,0,2))]), [3,4,1,2,4]);
    const month = page.locator('#calendar-month');
    const days = page.locator('#calendar-days .calendar-day');
    const next = page.getByRole('button', { name: 'Następny miesiąc' });
    const prev = page.getByRole('button', { name: 'Poprzedni miesiąc' });
    assert.equal(await month.textContent(), 'listopad 2026');
    const grid = await days.evaluateAll(cells => cells.map(cell => ({
      date: new Date(Number(cell.dataset.date)).toISOString().slice(0, 10),
      adjacent: cell.classList.contains('calendar-adjacent'),
      label: cell.getAttribute('aria-label'),
      color: getComputedStyle(cell.querySelector('.calendar-number')).color,
      left: cell.offsetLeft, top: cell.offsetTop
    })));
    const expected = Array.from({length:42}, (_, i) => new Date(Date.UTC(2026,9,26+i)).toISOString().slice(0,10));
    assert.deepEqual(grid.map(cell => cell.date), expected);
    assert.deepEqual(grid.map(cell => cell.adjacent), expected.map(date => !date.startsWith('2026-11')));
    for (const cell of grid) {
      const label = new Intl.DateTimeFormat('pl', {day:'numeric', month:'long', year:'numeric', timeZone:'UTC'}).format(new Date(cell.date));
      assert.ok(cell.label.startsWith(label), cell.date);
    }
    assert.notEqual(grid[0].color, grid[7].color);
    assert.equal(new Set(grid.slice(0,7).map(cell => cell.top)).size, 1);
    assert.equal(new Set(grid.slice(0,7).map(cell => cell.left)).size, 7);
    assert.equal(grid[0].left, grid[7].left);
    assert.ok(grid[7].top > grid[0].top);
    assert.equal(await page.locator('#next-room').textContent(), 'Pokój nr 4');
    assert.match(await page.locator('#next-date').textContent(), /7–8 listopada 2026/);
    assert.match(await page.locator('#calendar-next-room').textContent(), /Podłącz urządzenie/);
    await next.click();
    assert.equal(await month.textContent(), 'grudzień 2026');
    assert.ok(await days.filter({hasText:/^26$/}).evaluate(el => el.classList.contains('calendar-weekend')));
    await next.click();
    assert.equal(await month.textContent(), 'styczeń 2027');
    assert.ok(await days.filter({hasText:/^2$/}).evaluate(el => el.classList.contains('calendar-weekend')));
    await days.getByText('4', { exact: true }).click();
    assert.equal(await page.locator('#calendar-days [aria-pressed]').count(),0);
    await next.click();
    assert.equal(await page.locator('#calendar-days .calendar-day:not(.calendar-adjacent)').count(), 28);
    await page.clock.setFixedTime(new Date('2028-02-10T12:00:00Z'));
    await page.reload();
    assert.equal(await month.textContent(), 'luty 2028');
    assert.equal(await page.locator('#calendar-days .calendar-day:not(.calendar-adjacent)').count(), 29);
    await prev.click();
    assert.equal(await month.textContent(), 'styczeń 2028');
    await page.clock.setFixedTime(new Date('2026-11-04T12:00:00Z'));
    await page.reload();

    data = [announcement('b', long, {legacyHideKey:'shared'}), announcement('short','Krótki tekst.'),
      announcement('a', long, {publishedAt:'2026-01-02T12:00:00Z',legacyHideKey:'shared'}),
      announcement('future',long,{publishedAt:'2099-01-01'}), announcement('expired',long,{expiresAt:'2026-01-02'}), {id:'invalid'},
      announcement('invalid-expiry',long,{expiresAt:'not-a-date'})];
    await page.reload();
    const slide = page.locator('.announcement-entry');
    const position = page.locator('#announcement-position');
    const nextSlide = page.getByRole('button', {name:'Następne ogłoszenie'});
    const previousSlide = page.getByRole('button', {name:'Poprzednie ogłoszenie'});
    await page.locator('#ogloszenie-a').waitFor();
    assert.equal(await slide.count(),1);
    assert.equal(await position.textContent(),'1 / 3');
    assert.equal(await previousSlide.isDisabled(),true);
    await nextSlide.click();
    assert.equal(await slide.getAttribute('id'),'ogloszenie-b');
    await nextSlide.press('ArrowRight');
    assert.equal(await slide.getAttribute('id'),'ogloszenie-short');
    assert.equal(await slide.locator('.announcement-toggle').isVisible(),false);
    assert.equal(await nextSlide.isDisabled(),true);
    await previousSlide.click();
    await previousSlide.click();
    const swipe = dx => slide.locator('.announcement-body').evaluate((element, dx) => {
      const init = {pointerId:4, pointerType:'touch', isPrimary:true, bubbles:true, clientY:100};
      element.dispatchEvent(new PointerEvent('pointerdown', {...init,clientX:120}));
      element.dispatchEvent(new PointerEvent('pointerup', {...init,clientX:120+dx}));
    }, dx);
    await swipe(-90);
    assert.equal(await slide.getAttribute('id'),'ogloszenie-b');
    await swipe(90);
    assert.equal(await slide.getAttribute('id'),'ogloszenie-a');
    for (const width of [320, 360, 390, 430, 768, 1280]) {
      await page.setViewportSize({width,height:844});
      for (const theme of ['light','dark']) {
        await setTheme(page, theme);
        await page.waitForTimeout(50);
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
        assert.equal(await page.locator('#shortcut-open').evaluate(e => getComputedStyle(e).backgroundColor), 'rgb(8, 109, 114)');
        assert.equal(await page.locator('#shortcut-open').evaluate(e => getComputedStyle(e).color), 'rgb(255, 255, 255)');
        assert.equal(await page.locator('#announcements-card').evaluate(e => getComputedStyle(e).backgroundColor), 'rgb(255, 246, 175)');
        assert.equal(await page.locator('#announcements-heading').evaluate(e => getComputedStyle(e).fontWeight), '700');
        const first = page.locator('.announcement-entry').nth(0);
        assert.equal(await first.locator('.announcement-toggle').isVisible(), true);
        assert.ok(await first.locator('p').evaluate(e => Math.abs(e.clientHeight - parseFloat(getComputedStyle(e).lineHeight)*3) < 2));
        await first.locator('.announcement-toggle').click();
        assert.equal(await first.locator('.announcement-toggle').textContent(), 'Zwiń ↑');
        await nextSlide.click();
        assert.equal(await slide.locator('.announcement-toggle').getAttribute('aria-expanded'), 'false');
        await previousSlide.click();
        assert.equal(await slide.locator('.announcement-toggle').getAttribute('aria-expanded'), 'true');
        await first.locator('.announcement-toggle').click();
        assert.equal(await first.locator('.announcement-toggle').textContent(), 'Więcej ↓');
        if (process.env.SCREENSHOT_DIR) await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,`mobile-${width}-${theme}.png`),fullPage:true});
      }
    }
    assert.ok(await page.locator('#announcements-card').evaluate(e => e.compareDocumentPosition(document.querySelector('.intro')) & Node.DOCUMENT_POSITION_FOLLOWING));
    assert.equal(await page.locator('.announcement-date').first().textContent(), 'Opublikowano: 2 sty 2026');
    // Icon, 26px transparent circle, 44px hit target and keyboard operation.
    assert.equal(await page.locator('#shortcut-open svg').count(), 1);
    assert.equal(await page.locator('#shortcut-open svg use').getAttribute('href'), '#g19-desktop-icon');
    assert.equal(await page.locator('#shortcut-open').evaluate(e => getComputedStyle(e).color), 'rgb(255, 255, 255)');
    const dismiss = page.locator('.announcement-dismiss').first();
    assert.match(await dismiss.getAttribute('aria-label'), /na tym urządzeniu/);
    assert.deepEqual(await dismiss.evaluate(e => ({width:e.offsetWidth,height:e.offsetHeight,bg:getComputedStyle(e).backgroundColor,color:getComputedStyle(e).color,svg:e.querySelector('svg').getBoundingClientRect().width})), {width:44,height:44,bg:'rgba(0, 0, 0, 0)',color:'rgb(119, 102, 60)',svg:26});
    await page.locator('#announcements-open').click();
    assert.equal(await page.locator('#hidden-announcements-list button').count(),3);
    await page.getByRole('button', { name: 'Zamknij ogłoszenia' }).click();
    await dismiss.focus();
    await page.keyboard.press('Enter');
    assert.equal(await slide.getAttribute('id'),'ogloszenie-b');
    assert.equal(await position.textContent(),'1 / 2');
    assert.equal(await page.locator('.announcement-dismiss').first().evaluate(e => e === document.activeElement), true);
    await page.reload();
    await page.locator('#ogloszenie-b').waitFor();
    await page.goto(url + '#ogloszenie-a');
    await page.locator('#ogloszenie-a').waitFor();
    assert.deepEqual(await page.evaluate(() => JSON.parse(localStorage.getItem('goleszan19-hidden-announcements-v2'))),['a']);
    await nextSlide.click();
    assert.equal(await slide.getAttribute('id'),'ogloszenie-b');
    // Separate device/browser context still sees all announcements; JSON is unchanged.
    const other = await browser.newContext();
    const otherPage = await other.newPage();
    await otherPage.goto(url);
    await otherPage.locator('#ogloszenie-a').waitFor();
    await other.close();
    assert.deepEqual(data.map(item => item.id), ['b','short','a','future','expired','invalid','invalid-expiry']);
    await page.locator('.announcement-dismiss').first().click();
    await page.locator('.announcement-dismiss').first().click();
    assert.equal(await page.locator('#announcements-card').isVisible(), false);
    assert.equal(await page.locator('#announcements-card').evaluate(e => e.getBoundingClientRect().height), 0);
    const restore = page.locator('#announcements-open');
    assert.equal(await restore.evaluate(e => e === document.activeElement), true);
    await page.reload();
    assert.equal(await page.locator('#announcements-card').isVisible(), false);
    await restore.click();
    const hidden = page.locator('#hidden-announcements-list button');
    await hidden.first().waitFor();
    assert.equal(await hidden.count(), 3);
    if (process.env.AXE_PATH) {
      await page.addScriptTag({path:process.env.AXE_PATH});
      const violations = await page.evaluate(async () => (await axe.run({include:['#announcements-panel']})).violations);
      assert.deepEqual(violations.map(v => v.id), []);
    }
    const homeUrl = page.url();
    await hidden.filter({hasText:'Informacja a'}).click();
    assert.equal(page.url(), homeUrl);
    assert.deepEqual(await page.locator('.announcement-entry h3').allTextContents(), ['Informacja a']);
    await page.reload();
    await page.locator('#ogloszenie-a').waitFor();
    assert.equal(await page.locator('.announcement-entry').count(), 1);
    await page.locator('#chat-open').click();
    await page.locator('#discussion-view').waitFor();
    for (const title of ['Informacja b', 'Informacja short']) {
      await restore.click();
      await hidden.filter({hasText:title}).click();
      await page.locator('#harmonogram').waitFor();
      assert.deepEqual(await page.locator('.announcement-entry h3').allTextContents(), [title]);
      await page.waitForFunction(() => scrollY === 0);
    }
    // Editing keeps the same ID hidden; a different ID does not inherit its state.
    await dismiss.click();
    data[1] = {...data[1], title:'Zmieniony tytuł', version:2};
    await page.reload();
    await page.locator('#ogloszenie-a').waitFor();
    assert.equal(await position.textContent(),'1 / 2');
    data[1] = {...data[1], id:'new-id', publishedAt:'2026-02-01T12:00:00Z'};
    await page.reload();
    await page.locator('#ogloszenie-new-id').waitFor();
    assert.equal(await position.textContent(),'1 / 3');
    await page.evaluate(() => localStorage.setItem('goleszan19-hidden-announcements-v2', '{bad json'));
    await page.reload();
    await page.locator('#ogloszenie-new-id').waitFor();
    await page.evaluate(() => { Storage.prototype.setItem = () => { throw new DOMException('Quota exceeded', 'QuotaExceededError'); }; });
    await dismiss.click();
    assert.equal(await position.textContent(),'1 / 2');
    await restore.click();
    await hidden.filter({hasText:'Zmieniony tytuł'}).click();
    assert.equal(await slide.getAttribute('id'),'ogloszenie-new-id');
    assert.equal(await position.textContent(),'1 / 3');
    // System theme follows OS changes.
    await page.reload();
    await setTheme(page, 'system');
    await page.emulateMedia({colorScheme:'dark'});
    await page.waitForFunction(() => document.documentElement.dataset.theme === 'dark');
    assert.equal(await page.locator('html').getAttribute('data-theme'), 'dark');
    await page.emulateMedia({colorScheme:'light'});
    await page.waitForFunction(() => document.documentElement.dataset.theme === 'light');
    assert.equal(await page.locator('html').getAttribute('data-theme'), 'light');
    // The historical sample still exercises desktop overflow without shipping it.
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(artifactRoot,'announcements.json'),'utf8')), []);
    data = JSON.parse(fs.readFileSync(path.join(__dirname,'fixtures','legacy-announcements.json'),'utf8'));
    assert.equal(data.length, 1);
    assert.equal(data[0].expiresAt, '2026-11-16T00:00:00+01:00');
    assert.match(data[0].body, /TO JEST OGŁOSZENIE TESTOWE/);
    await page.reload();
    await page.waitForFunction(() => document.querySelector('.announcement-toggle')?.hidden === false);
    assert.ok(await page.locator('#announcements-card .announcement-body').evaluate(e => Math.abs(e.clientHeight - parseFloat(getComputedStyle(e).lineHeight)*3) < 2));
    if (process.env.SCREENSHOT_DIR) {
      for (const width of [360,1280]) {
        await page.setViewportSize({width,height:900});
        for (const theme of ['light','dark']) {
          await setTheme(page, theme);
          await page.waitForTimeout(250); // Poczekaj na przejście kolorów motywu przed zrzutem.
          await page.screenshot({path:path.join(process.env.SCREENSHOT_DIR,`sample-${width}-${theme}.png`),fullPage:true});
          if (process.env.AXE_PATH) {
            await page.addScriptTag({path:process.env.AXE_PATH});
            const audit = await page.evaluate(async () => (await axe.run({include:['#announcements-card','#shortcut-open']}, {runOnly:{type:'tag',values:['wcag2a','wcag2aa','wcag21aa','best-practice']}})).violations);
            assert.deepEqual(audit.flatMap(v => v.nodes.map(n => ({id:v.id,target:n.target}))), []);
          }
        }
      }
    }
    data = [announcement('fresh','Świeża wiadomość')];
    await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
    await page.waitForFunction(() => document.querySelector('.announcement-entry h3')?.textContent === 'Informacja fresh');
    data = [];
    await page.evaluate(() => window.dispatchEvent(new PageTransitionEvent('pageshow',{persisted:true})));
    await page.waitForFunction(() => document.querySelector('#announcements-card').hidden);
    data = [announcement('online','Nowa wiadomość')];
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await page.waitForFunction(() => !document.querySelector('#announcements-card').hidden);
    fail = true;
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await page.waitForFunction(() => document.querySelector('#announcements-card').hidden);
    fail = false;
    await page.evaluate(() => navigator.serviceWorker.ready);
    await page.reload();
    await page.waitForFunction(() => navigator.serviceWorker.controller);
    // Even a deliberately seeded stale PWA response must never be used for news.
    await page.evaluate(async () => {
      const c = await caches.open('goleszan19-shell-v13-11-0-f1-ui9');
      await c.put('./announcements.json',new Response('[{"stale":true}]'));
    });
    assert.deepEqual(await page.evaluate(async () => (await fetch('/rest/v1/rpc/g19_public_announcements', {method:'POST'})).json()), data);
    assert.ok(requests.some(headers => headers['cache-control']?.includes('no-cache')));
    await page.locator('#shortcut-open').click();
    assert.equal(await page.locator('#shortcut-help').isVisible(), true);
    await page.locator('#shortcut-close').click();
    await page.evaluate(() => {
      localStorage.setItem('cleaning-room', '2');
      localStorage.setItem('goleszan19-discussion-device', 'fixture-previously-registered');
    });
    await context.setOffline(true);
    await page.reload();
    await page.waitForFunction(() => document.querySelectorAll('#calendar-days .calendar-day').length >= 28);
    assert.equal(await page.locator('#announcements-card').isVisible(), false);
    assert.deepEqual(await page.evaluate(() => [
      localStorage.getItem('cleaning-room'), localStorage.getItem('goleszan19-discussion-device')
    ]), ['2','fixture-previously-registered']);
    assert.equal(await page.locator('#room-setup').isVisible(), false);
    assert.ok(await page.locator('#calendar-days .calendar-own').count() >= 2);
    await page.locator('#calendar-next-month').click();
    assert.ok(await page.locator('#calendar-days .calendar-day').count() >= 28);
    await context.setOffline(false);
    await page.evaluate(() => window.dispatchEvent(new Event('online')));
    await page.waitForFunction(() => !document.querySelector('#announcements-card').hidden);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
});

test('Warsaw expiry, live timers and local restore on devices in other timezones', async () => {
  const data = [
    announcement('permanent', 'Bez terminu'),
    announcement('date', 'Do końca dnia', {expiresAt:'2026-11-04'}),
    announcement('instant', 'Do konkretnej godziny', {expiresAt:'2026-11-05T00:00:02'}),
    announcement('future', 'Późniejsza publikacja', {publishedAt:'2026-11-05T00:00:03'}),
    announcement('invalid-date', 'Nieprawidłowa data', {expiresAt:'2026-02-30'}),
    announcement('invalid-type', 'Nieprawidłowy typ', {expiresAt:123}),
    announcement('invalid-empty', 'Pusty termin', {expiresAt:''})
  ];
  const server = http.createServer((req, res) => {
    const file = new URL(req.url, 'http://localhost').pathname;
    if (file === '/dyskusje/config.js') {
      res.setHeader('Content-Type','text/javascript');
      return res.end(testConfig);
    }
    if (file === publicRpc) {
      res.setHeader('Content-Type','application/json');
      return res.end(JSON.stringify(data));
    }
    const target = path.join(root, file === '/' ? 'index.html' : file);
    if (!fs.existsSync(target)) { res.writeHead(404); return res.end(); }
    res.setHeader('Content-Type', mimeTypes[path.extname(file)] || 'text/html');
    res.end(fs.readFileSync(target));
  });
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  const browser = await chromium.launch({headless:true, ...(process.env.CHROME_PATH ? {executablePath:process.env.CHROME_PATH} : {}), args:['--no-sandbox']});
  try {
    const pages = [];
    const errors = [];
    for (const timezoneId of ['America/Los_Angeles','Asia/Tokyo']) {
      const context = await browser.newContext({timezoneId,serviceWorkers:'block'});
      const page = await context.newPage();
      page.on('pageerror', e => errors.push(e.message));
      await page.clock.install({time:new Date('2026-11-04T22:59:58Z')});
      await page.clock.pauseAt(new Date('2026-11-04T22:59:59Z'));
      await page.goto(`http://127.0.0.1:${server.address().port}/`);
      await page.locator('#ogloszenie-permanent').waitFor();
      pages.push(page);
      const parsed = await page.evaluate(() => [
        parseAnnouncementDate('2026-11-04T12:30:00'),
        parseAnnouncementDate('2026-07-01T12:30'),
        parseAnnouncementDate('2026-11-04',true),
        parseAnnouncementDate('2026-03-29',true),
        parseAnnouncementDate('2026-10-25',true),
        parseAnnouncementDate('2026-10-25T02:30'),
        parseAnnouncementDate('2026-11-05T00:00:02+01:00'),
        parseAnnouncementDate('2026-11-04T23:00:02Z'),
        parseAnnouncementDate('2026-11-05T08:00:02+09:00')
      ].map(value => new Date(value).toISOString()));
      assert.deepEqual(parsed,[
        '2026-11-04T11:30:00.000Z','2026-07-01T10:30:00.000Z',
        '2026-11-04T23:00:00.000Z','2026-03-29T22:00:00.000Z',
        '2026-10-25T23:00:00.000Z','2026-10-25T00:30:00.000Z',
        '2026-11-04T23:00:02.000Z','2026-11-04T23:00:02.000Z','2026-11-04T23:00:02.000Z'
      ]);
      assert.equal(await page.evaluate(() => [
        '2026-03-29T02:30','2026-02-30','2026-11-04T24:00','bad',''
      ].every(value => Number.isNaN(parseAnnouncementDate(value)))),true);
      // W dni zmiany czasu sam dzień trwa odpowiednio 23 i 25 godzin.
      assert.deepEqual(await page.evaluate(() => ['2026-03-29','2026-10-25'].map(value =>
        (parseAnnouncementDate(value,true)-parseAnnouncementDate(value))/3600000)),[23,25]);
    }
    const [page, other] = pages;
    const hide = id => page.getByRole('button',{name:'Ukryj ogłoszenie na tym urządzeniu: Informacja '+id,exact:true}).click();
    await hide('permanent');
    await page.getByRole('button',{name:'Następne ogłoszenie'}).click();
    await hide('instant');
    assert.equal(await page.locator('.announcement-entry').count(),1);
    assert.equal(await other.locator('#announcement-position').textContent(),'1 / 3');
    // Dokładnie o północy w Warszawie ogłoszenie z samą datą znika na obu urządzeniach.
    for (const p of pages) await p.clock.runFor(1000);
    assert.equal(await page.locator('#announcements-card').isVisible(),false);
    assert.equal(await page.locator('#announcements-card').evaluate(e => e.getBoundingClientRect().height),0);
    assert.equal(await other.locator('#announcement-position').textContent(),'1 / 2');
    for (const id of ['permanent','instant']) {
      await page.locator('#announcements-open').click();
      await page.locator('#hidden-announcements-list button').filter({hasText:'Informacja '+id}).click();
    }
    assert.deepEqual(await page.locator('.announcement-entry h3').allTextContents(),['Informacja instant']);
    await hide('instant');
    for (const p of pages) await p.clock.runFor(2000);
    await page.locator('#announcements-open').click();
    assert.equal(await page.locator('#hidden-announcements-list button').count(),1);
    await page.getByRole('button', {name:'Zamknij ogłoszenia'}).click();
    assert.deepEqual(await other.locator('.announcement-entry h3').allTextContents(),['Informacja permanent']);
    // Termin nie usuwa wpisu z JSON i nie można go przywrócić lokalną funkcją.
    await hide('permanent');
    await page.locator('#announcements-open').click();
    await page.locator('#hidden-announcements-list button').first().click();
    assert.deepEqual(await page.locator('.announcement-entry h3').allTextContents(),['Informacja permanent']);
    assert.deepEqual(await page.evaluate(async () => (await fetch('/rest/v1/rpc/g19_public_announcements', {method:'POST'})).json()),data);
    // Zaplanowana publikacja również uwzględnia Warsaw i działa bez przeładowania.
    for (const p of pages) await p.clock.runFor(1000);
    assert.deepEqual(await page.locator('.announcement-entry h3').allTextContents(),['Informacja permanent']);
    await page.locator('#announcements-open').click();
    assert.equal(await page.locator('#hidden-announcements-list button').count(),2);
    await page.getByRole('button', {name:'Zamknij ogłoszenia'}).click();
    // Wpisy bez expiresAt pozostają aktywne także po miesiącu.
    for (const p of pages) {
      await p.clock.fastForward(16 * 86400000);
      await p.clock.fastForward(16 * 86400000);
    }
    assert.deepEqual(await page.locator('.announcement-entry h3').allTextContents(),['Informacja permanent']);
    // Zmiana terminu nie zmienia trwałego ID ani lokalnego ukrycia.
    data[2].expiresAt = '2099-12-31';
    await page.goto(new URL(page.url()).origin + '/');
    await page.reload();
    await page.locator('#ogloszenie-future').waitFor();
    assert.equal(await page.locator('#announcement-position').textContent(),'1 / 2');
    assert.deepEqual(errors,[]);
  } finally {
    await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
});
