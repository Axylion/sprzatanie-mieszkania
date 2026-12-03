const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');

const script = readFileSync(join(__dirname, '..', 'sw.js'), 'utf8');
const scope = 'https://fixture.example/app/';
const routes = [
  '#calendar-title', '#dyskusje',
  '#dyskusje/prywatne/12345678-1234-abcd-1234-123456789abc', '#ogloszenie-old'
];

function fixture(navigation, focusFails = false, openFails = false, existing = true) {
  const handlers = {};
  const calls = [];
  const client = {
    url: scope + '?source=fixture#previous',
    async navigate(url) {
      calls.push(['navigate', url]);
      if (navigation === 'reject') throw new Error('window closed');
      if (navigation === 'null') return null;
      if (navigation === 'invalid') return {};
      return {
        async focus() {
          calls.push(['focus']);
          if (focusFails) throw new Error('focus denied');
        }
      };
    }
  };
  const self = {
    registration: { scope, showNotification: async (...args) => calls.push(['show', ...args]) },
    addEventListener: (name, listener) => { handlers[name] = listener; },
    clients: {
      async matchAll() {
        return [{ url: 'https://fixture.example/elsewhere' }, ...(existing ? [client, { url: scope }] : [])];
      },
      async openWindow(url) {
        calls.push(['open', url]);
        if (openFails) throw new Error('open denied');
        return null;
      }
    }
  };
  vm.runInNewContext(script, { self, URL });
  return { handlers, calls };
}

for (const [name, mode, focusFails, openFails, existing, expected] of [
  ['first eligible tab / PWA WindowClient', 'ok', false, false, true, ['navigate', 'focus']],
  ['focus rejected after successful navigation', 'ok', true, false, true, ['navigate', 'focus']],
  ['navigation rejected', 'reject', false, false, true, ['navigate', 'open']],
  ['navigation returned null', 'null', false, false, true, ['navigate', 'open']],
  ['navigation returned no usable WindowClient', 'invalid', false, false, true, ['navigate', 'open']],
  ['app closed, openWindow returned null', 'ok', false, false, false, ['open']],
  ['openWindow rejected', 'reject', false, true, true, ['navigate', 'open']]
]) {
  test(name, async () => {
    for (const target of routes) {
      const { handlers, calls } = fixture(mode, focusFails, openFails, existing);
      let pending;
      handlers.notificationclick({
        notification: { data: { target }, close: () => calls.push(['close']) },
        waitUntil: promise => { pending = promise; }
      });
      assert.equal(typeof pending?.then, 'function');
      await pending;
      assert.deepEqual(calls.map(([operation]) => operation), ['close', ...expected]);
      for (const [operation, url] of calls.filter(([, destination]) => destination)) {
        assert.equal(url, scope + (operation === 'navigate' ? '?source=fixture' : '') + target);
      }
    }
  });
}

test('invalid routes do not navigate or open a window', () => {
  for (const target of ['https://elsewhere.example', '//elsewhere.example', '#dyskusje/prywatne/not-a-uuid', {}, null]) {
    const { handlers, calls } = fixture('ok');
    handlers.notificationclick({
      notification: { data: { target }, close: () => calls.push(['close']) },
      waitUntil: () => assert.fail('invalid route')
    });
    assert.deepEqual(calls, [['close']]);
  }
});

test('payload preserves calendar, chat, private privacy and announcement presentation', async () => {
  const { pushPayload } = await import('../supabase/functions/g19-deliver/events.mjs');
  for (const [item, title, body] of [
    [{ id: '1', category: 'duties', duty_saturday: '2026-12-12', target: routes[0] }, 'Przypomnienie o sprzątaniu', 'Twój dyżur: 12–13 grudnia 2026 (sobota–niedziela).'],
    [{ id: '2', category: 'messages', room: 2, message: 'Test', target: routes[1] }, 'Goleszan 19 · Nowa wiadomość', 'Pokój nr 2: Test'],
    [{ id: '3', category: 'messages', kind: 'private', room: 2, message: 'hidden', target: routes[2] }, 'Goleszan 19 · Nowa wiadomość prywatna', 'Nowa wiadomość prywatna od pokoju nr 2'],
    [{ id: '4', category: 'announcements', announcement_title: 'Tytuł', announcement_summary: 'Treść', target: routes[3] }, 'Tytuł', 'Treść']
  ]) {
    const payload = pushPayload(item);
    if (item.kind === 'private') assert.doesNotMatch(JSON.stringify(payload), /hidden/);
    const { handlers, calls } = fixture('ok');
    let pending;
    handlers.push({ data: { json: () => payload }, waitUntil: promise => { pending = promise; } });
    await pending;
    const [[operation, actualTitle, options]] = calls;
    assert.equal(operation, 'show');
    assert.equal(actualTitle, title);
    assert.equal(options.body, body);
    assert.equal(options.icon, scope + 'icon-192.png');
    assert.equal(options.data.target, item.target);
  }
});
