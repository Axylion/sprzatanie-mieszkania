const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { readFile } = require('node:fs/promises');
const { join, extname } = require('node:path');
const { test } = require('node:test');
const { chromium, firefox } = require('playwright');

const root = process.env.F1_ARTIFACT_ROOT || join(__dirname, '..');
const routes = ['administracja', 'dyskusje', 'poradnik', 'harmonogram', 'calendar-title'];
const mime = { '.js':'text/javascript', '.css':'text/css', '.html':'text/html', '.json':'application/json' };

for (const engine of [chromium, firefox]) {
  test(`${engine.name()}: canonical calendar requests and one initialization`, async t => {
    const server = createServer(async (req, res) => {
      const path = new URL(req.url, 'http://localhost').pathname.replace(/^\/sprzatanie-mieszkania(?=\/|$)/, '');
      if (path.startsWith('/rest/')) return res.writeHead(200, {'Content-Type':'application/json'}).end('[]');
      if (path === '/dyskusje/config.js') return res.writeHead(200, {'Content-Type':'text/javascript'})
        .end('window.goleszanDiscussionsConfig={url:location.origin,publishableKey:"fixture"};');
      let file = path.slice(1) || 'index.html';
      let data;
      try { data = await readFile(join(root,file)); }
      catch { file = 'index.html'; data = await readFile(join(root,file)); }
      res.writeHead(200, {'Content-Type':mime[extname(file)] || 'application/octet-stream'}).end(data);
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    t.after(() => { server.closeAllConnections(); server.close(); });
    const browser = await engine.launch({executablePath:engine === chromium ? process.env.CHROME_PATH : undefined});
    t.after(() => browser.close());
    const origin = 'http://127.0.0.1:' + server.address().port;
    const failures = [];
    const evidence = [];
    for (const prefix of ['','/sprzatanie-mieszkania']) {
      for (const [path, hash] of [['/',''], ['/index.html',''], ...routes.flatMap(route =>
        [[`/${route}`, '#' + route], [`/${route}/`, '#' + route]]), ['/administracja/#dyskusje','#dyskusje']]) {
        const ctx = await browser.newContext({serviceWorkers:'block'});
        await ctx.addInitScript(() => {
          let details;
          let initialized = 0;
          Object.defineProperty(window, 'g19CalendarDetails', {
            configurable:true,
            get: () => details,
            set: value => {
              const tooltips = value.tooltips;
              value.tooltips = (...args) => { initialized++; return tooltips(...args); };
              details = value;
            }
          });
          window.calendarInitializations = () => initialized;
        });
        const page = await ctx.newPage();
        const requested = [];
        const errors = [];
        const network = [];
        const calendarPath = raw => {
          const u = new URL(raw);
          return u.pathname.endsWith('/kalendarz/kalendarz.js') ? u.pathname + u.search : null;
        };
        page.on('request', req => {
          const calendar = calendarPath(req.url());
          if (calendar) requested.push(calendar);
        });
        page.on('response', res => {
          const calendar = calendarPath(res.url());
          if (calendar) network.push({calendar,status:res.status()});
        });
        page.on('requestfailed', req => {
          const calendar = calendarPath(req.url());
          if (calendar) network.push({calendar,error:req.failure()?.errorText});
        });
        page.on('pageerror', error => errors.push(error.message));
        const input = origin + prefix + path.replace(/#.*/, '') + '?fixture=1' + (path.includes('#') ? hash : '');
        const canonical = origin + prefix + (path === '/index.html' ? path : '/') + '?fixture=1' + hash;
        await page.goto(input, {waitUntil:'commit'});
        await page.waitForURL(canonical, {waitUntil:'load'});
        await page.locator('#calendar-days .calendar-day').first().waitFor({state:'attached'});
        const init = await page.evaluate(() => window.calendarInitializations());
        const css = await page.locator('head > link[rel=stylesheet]').evaluateAll(links =>
          links.map(link => [new URL(link.href).pathname, Boolean(link.sheet?.cssRules.length)]).sort());
        const row = { input:input.slice(origin.length), canonical:page.url().slice(origin.length), requested, network, init, css, errors };
        evidence.push(row);
        try {
          assert.deepEqual(requested, [prefix + '/kalendarz/kalendarz.js?v=ui8']);
          assert.deepEqual(network, [{calendar:prefix + '/kalendarz/kalendarz.js?v=ui8',status:200}]);
          assert.equal(init, 1);
          assert.deepEqual(css, ['dyskusje/dyskusje.css', 'kalendarz/kalendarz.css', 'poradnik/poradnik.css']
            .map(file => [prefix + '/' + file, true]));
          assert.deepEqual(errors, []);
        } catch (error) { failures.push({ input:row.input, reason:error.message }); }
        await ctx.close();
      }
    }
    if (process.env.G19_ROUTE_EVIDENCE) {
      const { writeFile } = require('node:fs/promises');
      await writeFile(join(process.env.G19_ROUTE_EVIDENCE, engine.name() + '.json'), JSON.stringify(evidence, null, 2) + '\n');
    }
    assert.deepEqual(failures, []);
  });
}
