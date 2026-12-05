const assert = require('node:assert/strict');
const { statSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const { chromium, devices } = require('playwright');

const origin = 'http://127.0.0.1:18743';
const api = 'https://localnotif.supabase.co';
const root = process.env.G19_TEST_DIST || join(__dirname, '..');
const capabilities = { version: 1, replies: true, privateChat: true, notificationInboxV3: true };
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

function deferred() {
  let release;
  const wait = new Promise(resolve => { release = resolve; });
  return { wait, release };
}

function snapshot(counts) {
  const items = counts.map((count, i) => ({
    id: 'group:' + i, kind: 'group', title: 'Rozmowa ' + i,
    description: 'Wiadomość testowa', target: '#dyskusje', category: 'messages',
    count, read: false, createdAt: '2026-01-15T12:00:00Z'
  }));
  return {
    items, unread: items.length, chatUnread: counts.reduce((total, count) => total + count, 0),
    announcementsUnread: 0, ordinaryCount: 0, expirations: [],
    ordinaryUnread: [], groupsThrough: {}, presenceItems: []
  };
}

test('NOTIF-01-r5 connection recovery', async t => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH, args: ['--no-sandbox'] });
  t.after(() => browser.close());

  async function fixture(fn, cold = false) {
    const context = await browser.newContext({ ...devices['Pixel 7'], serviceWorkers: 'block' });
    const firstCapabilities = deferred();
    const heldInbox = deferred();
    const request = { capabilities: 0, inbox: 0, concurrent: 0, peak: 0, activeCapabilities: 0, peakCapabilities: 0, limits: [] };
    const mode = { inbox: 'old', capabilities: cold ? 'hold' : 'ok' };
    let navigations = 0;
    try {
      await context.addInitScript(() => {
        localStorage.setItem('goleszan19-discussion-device', '0'.repeat(64));
      });
      await context.route('**/*', async route => {
        const url = new URL(route.request().url());
        if (url.origin === origin && route.request().method() === 'GET') {
          if (url.pathname === '/dyskusje/config.js') {
            return route.fulfill({ contentType: 'application/javascript', body:
              'window.goleszanDiscussionsConfig={url:"https://localnotif.supabase.co",publishableKey:"sb_publishable_testing"};' });
          }
          const path = join(root, url.pathname === '/' ? 'index.html' : url.pathname);
          if (statSync(path, { throwIfNoEntry: false })?.isFile()) return route.fulfill({ path });
        }
        if (url.origin !== api || !url.pathname.startsWith('/rest/v1/rpc/')) return route.abort();
        const rpc = url.pathname.split('/').at(-1);
        const unavailable = () => route.fulfill({ status: 503, json: { message: 'fixture_unavailable' } });
        if (rpc === 'g19_chat_capabilities') {
          request.capabilities++;
          request.activeCapabilities++;
          request.peakCapabilities = Math.max(request.peakCapabilities, request.activeCapabilities);
          try {
            if (mode.capabilities === 'hold') {
              await firstCapabilities.wait;
              return await unavailable();
            }
            return await route.fulfill({ json: capabilities });
          } finally {
            request.activeCapabilities--;
          }
        }
        if (rpc === 'g19_notification_view_v3') {
          request.inbox++;
          request.limits.push(route.request().postDataJSON().p_limit);
          request.concurrent++;
          request.peak = Math.max(request.peak, request.concurrent);
          try {
            const response = mode.inbox;
            if (response === 'hold') {
              await heldInbox.wait;
              return await route.fulfill({ json: snapshot([69]) });
            }
            if (response === 'fail') return await unavailable();
            if (response === 'invalid') return await route.fulfill({ json: { items: [], unread: 0 } });
            const counts = response === 'new' ? [50, 4, 2] : response === 'empty' ? [] : [3];
            const data = snapshot(counts);
            if (response === 'paged') data.ordinaryCount = 101;
            return await route.fulfill({ json: data });
          } finally {
            request.concurrent--;
          }
        }
        const payload = {
          g19_read: { messages: [], room: 1, version: 1 },
          g19_my_devices: [],
          g19_private_list: { items: [], room: 1, unread: 0 }
        };
        return route.fulfill({ json: payload[rpc] ?? {} });
      });
      const page = await context.newPage();
      page.on('framenavigated', frame => { if (frame === page.mainFrame()) navigations++; });
      await page.clock.install();
      await page.goto(origin + '/');
      await page.locator('#notification-open').click();

      function state() {
        return page.evaluate(() => ({
          hidden: document.hidden, online: navigator.onLine,
          status: document.querySelector('.notification-status-title').textContent,
          empty: !document.querySelector('#notification-empty').hidden,
          inbox: document.querySelector('#notification-count').textContent,
          chat: document.querySelector('#chat-count').textContent,
          rows: [...document.querySelectorAll('#notification-list .notification-message-count')].map(e => e.textContent)
        }));
      }

      async function waitFor(pred) {
        let last;
        for (let i = 0; i < 80; i++) {
          last = await state();
          if (pred(last)) return last;
          await delay(25);
        }
        assert.fail('Unexpected inbox state: ' + JSON.stringify(last));
      }

      async function counts(expected) {
        const last = await waitFor(s => s.chat === String(expected) && !s.status);
        if (expected === 56) {
          assert.deepEqual(last.rows, ['50', '4', '2']);
          assert.equal(last.inbox, '3');
        }
        return last;
      }

      async function event(type) {
        await page.evaluate(type => {
          if (type === 'visibilitychange') document.dispatchEvent(new Event(type));
          else if (type === 'pageshow') window.dispatchEvent(new PageTransitionEvent(type, { persisted: true }));
          else window.dispatchEvent(new Event(type));
        }, type);
      }

      async function offline(value) {
        await context.setOffline(value);
        await page.waitForFunction(value => navigator.onLine !== value, value);
      }

      if (!cold) {
        await counts(3);
        await page.clock.runFor(300);
        await delay(80);
      }
      await fn({ page, firstCapabilities, heldInbox, request, mode, state, waitFor, counts, event, offline });
      assert.equal(navigations, 1, 'same document without reload');
      assert.ok(request.peak <= 1, 'one inbox read at a time');
      assert.ok(request.peakCapabilities <= 1, 'one capabilities request at a time');
    } finally {
      firstCapabilities.release();
      heldInbox.release();
      await context.close();
    }
  }

  await t.test('online while initial capabilities are pending', () => fixture(async f => {
    await f.waitFor(s => s.status === 'Wczytywanie powiadomień…');
    await f.offline(true);
    await f.waitFor(s => s.status === 'Brak połączenia.' && !s.empty);
    f.mode.capabilities = 'ok';
    f.mode.inbox = 'new';
    await f.offline(false);
    await delay(100);
    assert.equal(f.request.capabilities, 1);
    assert.equal(f.request.inbox, 0);
    f.firstCapabilities.release();
    await f.counts(56);
    assert.equal(f.request.capabilities, 2);
    assert.equal(f.request.inbox, 1);
  }, true));

  await t.test('a pending capability failure receives one delayed retry when online arrived first', () => fixture(async f => {
    await f.waitFor(s => s.status === 'Wczytywanie powiadomień…');
    f.mode.capabilities = 'ok';
    f.mode.inbox = 'new';
    await f.event('online');
    assert.equal(f.request.capabilities, 1);
    f.firstCapabilities.release();
    await f.waitFor(s => s.status === 'Nie można pobrać powiadomień.' && !s.empty);
    await f.page.clock.runFor(450);
    assert.equal(f.request.capabilities, 1);
    assert.equal(f.request.inbox, 0);
    await f.page.clock.runFor(650);
    await f.counts(56);
    assert.equal(f.request.capabilities, 2);
    assert.equal(f.request.inbox, 1);
  }, true));

  await t.test('API comes back after online and one delayed retry updates both counters', () => fixture(async f => {
    const before = f.request.inbox;
    await f.offline(true);
    await f.waitFor(s => s.status === 'Brak połączenia' && s.chat === '3' && !s.empty);
    f.mode.inbox = 'fail';
    await f.offline(false);
    await f.waitFor(s => s.status === 'Nie można odświeżyć powiadomień.' && s.chat === '3' && !s.empty);
    assert.equal(f.request.inbox, before + 1);
    await f.page.clock.runFor(450);
    assert.equal(f.request.inbox, before + 1, 'retry gives transport time to recover');
    f.mode.inbox = 'new';
    await f.page.clock.runFor(650);
    await f.counts(56);
    assert.equal(f.request.inbox, before + 2);
  }));

  for (const trigger of ['visibilitychange', 'pageshow']) {
    await t.test(trigger + ' recovers without an online event', () => fixture(async f => {
      f.mode.inbox = 'new';
      const before = f.request.inbox;
      await f.page.evaluate(trigger => {
        Object.defineProperty(document, 'hidden', { configurable: true, get: () => true });
        document.dispatchEvent(new Event('visibilitychange'));
        Object.defineProperty(document, 'hidden', { configurable: true, get: () => false });
        if (trigger === 'visibilitychange') document.dispatchEvent(new Event(trigger));
        else window.dispatchEvent(new PageTransitionEvent(trigger, { persisted: true }));
      }, trigger);
      await f.counts(56);
      assert.equal(f.request.inbox, before + 1);
    }));
  }

  await t.test('burst with a slow read keeps only one trailing refresh at the new page limit', () => fixture(async f => {
    f.mode.inbox = 'paged';
    await f.page.clock.runFor(300);
    await f.event('online');
    await f.page.locator('#notification-more').waitFor();
    f.mode.inbox = 'hold';
    await f.page.clock.runFor(300);
    const before = f.request.inbox;
    await f.event('visibilitychange');
    await f.event('focus');
    await f.event('pageshow');
    await f.page.locator('#notification-more').click();
    await f.event('g19-private-read');
    await f.event('online');
    await delay(100);
    assert.equal(f.request.inbox, before + 1);
    f.mode.inbox = 'new';
    f.heldInbox.release();
    await f.counts(56);
    assert.equal(f.request.inbox, before + 2);
    assert.deepEqual(f.request.limits.slice(-2), [50, 100]);
  }));

  await t.test('persistent 503 has a fixed recovery budget, then only the normal poll', () => fixture(async f => {
    const before = f.request.inbox;
    await f.offline(true);
    await f.waitFor(s => s.status === 'Brak połączenia');
    f.mode.inbox = 'fail';
    await f.offline(false);
    await f.waitFor(s => s.status === 'Nie można odświeżyć powiadomień.' && !s.empty && s.chat === '3');
    await f.page.clock.runFor(1200);
    await delay(75);
    await f.page.clock.runFor(5000);
    assert.equal(f.request.inbox, before + 2);
    await f.page.evaluate(() => { document.hasFocus = () => false; });
    await f.page.clock.runFor(9500);
    await delay(100);
    assert.equal(f.request.inbox, before + 3, 'one ordinary poll at 15s, no extra retry');
    await f.page.clock.runFor(1500);
    assert.equal(f.request.inbox, before + 3);
    assert.equal((await f.state()).empty, false);
  }));

  await t.test('second outage invalidates a late response and one later online resumes', () => fixture(async f => {
    await f.offline(true);
    await f.waitFor(s => s.status === 'Brak połączenia');
    f.mode.inbox = 'hold';
    await f.offline(false);
    await delay(100);
    const before = f.request.inbox;
    assert.equal(f.request.concurrent, 1);
    await f.offline(true);
    await f.waitFor(s => s.status === 'Brak połączenia' && s.chat === '3');
    f.mode.inbox = 'new';
    await f.offline(false);
    await delay(100);
    assert.equal(f.request.inbox, before);
    await f.page.evaluate(() => {
      const badge = document.querySelector('#chat-count');
      window.observedChatCounts = [];
      new MutationObserver(() => window.observedChatCounts.push(badge.textContent))
        .observe(badge, { childList: true });
    });
    f.heldInbox.release();
    await f.counts(56);
    assert.equal(f.request.inbox, before + 1);
    assert.equal((await f.state()).empty, false);
    assert.equal(await f.page.evaluate(() => window.observedChatCounts.includes('69')), false);
  }));

  await t.test('second outage cancels the delayed retry, no read while offline', () => fixture(async f => {
    await f.offline(true);
    await f.waitFor(s => s.status === 'Brak połączenia');
    f.mode.inbox = 'fail';
    await f.offline(false);
    await f.waitFor(s => s.status === 'Nie można odświeżyć powiadomień.');
    const before = f.request.inbox;
    await f.offline(true);
    await f.page.clock.runFor(1500);
    assert.equal(f.request.inbox, before);
    await f.waitFor(s => s.status === 'Brak połączenia' && !s.empty && s.chat === '3');
    f.mode.inbox = 'new';
    await f.offline(false);
    await f.counts(56);
    assert.equal(f.request.inbox, before + 1);
  }));

  await t.test('malformed success preserves the snapshot, confirmed empty clears both counters', () => fixture(async f => {
    await f.offline(true);
    await f.waitFor(s => s.status === 'Brak połączenia');
    f.mode.inbox = 'invalid';
    await f.offline(false);
    await f.waitFor(s => s.status === 'Nie można odświeżyć powiadomień.' && s.chat === '3' && !s.empty);
    f.mode.inbox = 'empty';
    await f.page.clock.runFor(300);
    await f.event('pageshow');
    await f.waitFor(s => s.empty && s.chat === '0' && s.inbox === '0' && s.rows.length === 0);
  }));
});
