const assert = require('node:assert/strict');
const { readFile, mkdir } = require('node:fs/promises');
const { extname, join, resolve } = require('node:path');
const { test } = require('node:test');
const { chromium } = require('playwright');

const root = process.env.G19_VISUAL_ROOT || resolve(__dirname, '..');
const baseline = Boolean(process.env.G19_VISUAL_ROOT);
const screenshots = process.env.G19_VISUAL_SCREENSHOTS;
const mime = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.json': 'application/json' };

test('UI10-r3 presentation across desktop and mobile, with both themes', async t => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH });
  t.after(() => browser.close());
  if (screenshots) await mkdir(screenshots, { recursive: true });

  async function check(width, theme) {
    const context = await browser.newContext({ viewport: { width, height: 900 }, serviceWorkers: 'block' });
    try {
      await context.addInitScript(value => localStorage.setItem('cleaning-theme', value), theme);
      await context.route('**/*', async route => {
        const url = new URL(route.request().url());
        if (url.hostname === 'localhost') {
          const file = url.pathname.slice(1) || 'index.html';
          const body = file === 'dyskusje/config.js'
            ? 'window.goleszanDiscussionsConfig={url:"https://fixture.supabase.co",publishableKey:"sb_publishable_test",adminEmail:"admin@example.test"};'
            : await readFile(join(root, file)).catch(() => null);
          if (body === null) return route.fulfill({ status: 404 });
          return route.fulfill({ contentType: mime[extname(file)] || 'application/octet-stream', body });
        }
        if (url.hostname !== 'fixture.supabase.co') return route.abort();
        const endpoint = url.pathname.split('/').at(-1);
        const responses = {
          token: { access_token: 'fixture-admin', expires_in: 3600 },
          g19_rooms: [1, 2, 3, 4].map(room => ({ room, occupied: false })),
        };
        return route.fulfill({ json: responses[endpoint] ?? [], headers: { 'Access-Control-Allow-Origin': '*' } });
      });
      const page = await context.newPage();
      page.setDefaultTimeout(7000);
      const shot = async name => {
        if (screenshots && width !== 320) {
          await page.screenshot({ path: join(screenshots, `${baseline ? 'before' : 'after'}-${name}-${theme}-${width}.png`), fullPage: true });
        }
      };
      const fits = () => page.evaluate(() => document.documentElement.scrollWidth <= innerWidth);
      const css = (selector, property) => page.locator(selector).first().evaluate((el, key) => getComputedStyle(el)[key], property);
      await page.goto('http://localhost/#ustawienia');
      const legend = page.getByText('Wybierz swój pokój, aby podłączyć urządzenie.', { exact: true });
      await legend.waitFor();
      assert.equal(await css('.cleaning-rules > h2', 'fontSize'), baseline ? '20px' : '22px');
      assert.equal(await css('#settings-title', 'fontSize'), baseline ? '20px' : '22px');
      assert.equal(await css('#room-setup legend', 'fontSize'), baseline ? '16px' : '15px');
      assert.ok(await fits());
      await page.evaluate(() => {
        const days = [...document.querySelectorAll('#calendar-days .calendar-weekend:not(.calendar-adjacent)')];
        const weekends = days.map(day => Number(day.dataset.date))
          .filter(day => new Date(day).getUTCDay() === 6);
        const own = weekends[0];
        const other = weekends.find(day => roomFor(day) !== roomFor(own));
        selectedRoom = String(roomFor(own));
        for (const day of [own, other]) {
          missed.set(new Date(day).toISOString().slice(0, 10), roomFor(day));
        }
        renderCalendar();
      });
      await shot('home');
      await page.locator('#announcements-open').click();
      const off = page.locator('#announcements-panel .push-switch');
      assert.equal(await off.getAttribute('aria-checked'), 'false');
      const notification = await off.evaluate(el => ({
        track: getComputedStyle(el, '::before').backgroundColor,
        label: getComputedStyle(el.querySelector('.push-state')).color,
      }));
      const calendar = {
        fill: await css('#calendar-days .calendar-missed-own', 'backgroundColor'),
        mark: await page.locator('#calendar-days .calendar-missed-other').first()
          .evaluate(el => getComputedStyle(el, '::before').backgroundColor),
      };
      const red = 'rgb(253, 106, 158)';
      const darkInk = 'rgb(3, 23, 32)';
      const dark = theme === 'dark';
      if (!baseline) {
        const announcementTitleSize = await css('#announcements-title', 'fontSize');
        await page.keyboard.press('Escape');
        await page.locator('#shortcut-open').click();
        await page.getByRole('dialog', { name: 'Dodaj Goleszan 19' }).waitFor();
        assert.equal(await css('#shortcut-title', 'fontSize'), announcementTitleSize);
        assert.ok(await page.locator('#shortcut-help').evaluate(el => el.scrollWidth <= el.clientWidth));
        await page.locator('#shortcut-close').click();
        const titleWeight = await page.locator('#notification-list').evaluate(list => {
          const title = document.createElement('strong');
          title.textContent = 'Przypomnienie o niewykonanym dyżurze';
          const item = document.createElement('li');
          item.append(title);
          list.append(item);
          const weight = getComputedStyle(title).fontWeight;
          item.remove();
          return weight;
        });
        assert.equal(titleWeight, '700');
        const tracks = await page.locator('[data-push-category="duties"]').evaluate(el => {
          const saved = el.getAttribute('aria-checked');
          const styles = ['true', 'false'].map(state => {
            el.setAttribute('aria-checked', state);
            const track = getComputedStyle(el, '::before');
            return { fill: track.backgroundColor, border: track.borderTopColor, shadow: track.boxShadow };
          });
          el.setAttribute('aria-checked', saved);
          return styles;
        });
        assert.notEqual(tracks[0].fill, red);
        assert.equal(tracks[0].fill, tracks[0].border);
        assert.equal(tracks[1].fill, red);
        for (const track of tracks) assert.match(track.shadow, /inset/);
        await page.locator('#announcements-open').click();
      }
      assert.deepEqual(notification, {
        track: baseline ? 'rgb(212, 68, 84)' : red,
        label: baseline ? (dark ? 'rgb(255, 164, 174)' : 'rgb(161, 42, 54)') : red,
      });
      assert.deepEqual(calendar, {
        fill: baseline ? (dark ? 'rgb(134, 59, 91)' : 'rgb(141, 54, 88)') : red,
        mark: baseline ? (dark ? 'rgb(246, 142, 175)' : 'rgb(188, 66, 105)') : red,
      });
      await shot('notifications');
      await page.keyboard.press('Escape');
      if (!baseline) {
        await page.evaluate(() => {
          calendarMonth.setTime(Date.UTC(2026, 10, 1));
          const missedWeekends = ['2026-10-31', '2026-11-28'];
          selectedRoom = String(roomFor(Date.parse(missedWeekends[0])));
          missed.clear();
          for (const date of missedWeekends) missed.set(date, roomFor(Date.parse(date)));
          renderCalendar();
        });
        const day = date => page.locator(`#calendar-days [data-date="${Date.parse(date)}"]`);
        const holiday = day('2026-11-11');
        const missedDuty = day('2026-11-28');
        const combined = day('2026-11-01');
        const appearance = cell => cell.evaluate(el => {
          const number = getComputedStyle(el.querySelector('.calendar-number'));
          return {
            fill: getComputedStyle(el).backgroundColor,
            number: number.color,
            mark: number.textDecorationLine,
          };
        });
        const holidayStyle = await appearance(holiday);
        const missedStyle = await appearance(missedDuty);
        const combinedStyle = await appearance(combined);
        assert.equal(holidayStyle.number, dark ? 'rgb(255, 223, 121)' : 'rgb(121, 81, 0)');
        assert.equal(missedStyle.fill, red);
        assert.equal(await css('.legend-missed', 'backgroundColor'), red);
        assert.equal(combinedStyle.fill, missedStyle.fill);
        assert.notEqual(holidayStyle.fill, missedStyle.fill);
        assert.equal(missedStyle.mark, 'none');
        assert.equal(holidayStyle.mark, 'none');
        assert.equal(combinedStyle.mark, 'underline');
        assert.equal(missedStyle.number, darkInk);
        assert.equal(combinedStyle.number, darkInk);
        assert.match(await holiday.getAttribute('aria-label'), /Narodowe Święto Niepodległości/);
        assert.match(await missedDuty.getAttribute('aria-label'), /Dyżur niewykonany/);
        const combinedLabel = await combined.getAttribute('aria-label');
        assert.match(combinedLabel, /Dyżur niewykonany/);
        assert.match(combinedLabel, /Wszystkich Świętych/);
        const tooltip = page.getByRole('tooltip');
        await combined.focus();
        await tooltip.getByText('Wszystkich Świętych', { exact: true }).waitFor();
        assert.match(await tooltip.textContent(), /Dyżur niewykonany/);
        const bounds = await tooltip.boundingBox();
        assert.ok(bounds.x >= 0 && bounds.x + bounds.width <= width);
        assert.ok(await fits());
        await page.keyboard.press('Escape');
        await tooltip.waitFor({ state: 'hidden' });
        if (screenshots) {
          await combined.blur();
          await page.locator('#calendar-days').screenshot({
            path: join(screenshots, `calendar-${theme}-${width}.png`),
          });
        }
      }
      await page.goto('http://localhost/#administracja');
      await page.getByLabel('Hasło').fill('fixture-password');
      await page.getByRole('button', { name: 'Zaloguj się' }).click();
      await page.locator('#admin-sections [data-section=duties]').click();
      const missed = page.locator('#admin-duty-missed');
      await missed.check();
      assert.equal(await page.locator('#admin-duty-preview-status').textContent(), 'Niewykonany');
      const duty = await page.evaluate(() => ({
        checkbox: getComputedStyle(document.getElementById('admin-duty-missed')).backgroundColor,
        text: getComputedStyle(document.getElementById('admin-duty-preview-status')).color,
        icon: getComputedStyle(document.querySelector('#admin-duty-preview-status').parentElement.querySelector('svg')).color,
      }));
      assert.deepEqual(duty, {
        checkbox: baseline ? 'rgb(194, 36, 49)' : red,
        text: baseline ? (dark ? 'rgb(255, 157, 167)' : 'rgb(185, 35, 48)') : red,
        icon: baseline ? (dark ? 'rgb(255, 157, 167)' : 'rgb(185, 35, 48)') : red,
      });
      const button = page.locator('#admin-refresh');
      const neighbors = () => Promise.all(['#admin-title', '#admin-refresh', '#admin-logout', '#admin-sections']
        .map(selector => page.locator(selector).boundingBox()));
      const before = await neighbors();
      await button.click();
      const feedback = page.getByText('Dane odświeżone.', { exact: true });
      await feedback.waitFor();
      assert.ok(await fits());
      if (!baseline) {
        assert.deepEqual(await neighbors(), before);
        assert.ok((await feedback.boundingBox()).x + (await feedback.boundingBox()).width <= before[1].x);
        assert.equal(await css('#admin-refresh-status', 'borderTopWidth'), '0px');
        assert.equal(await css('#admin-refresh-status', 'backgroundColor'), 'rgba(0, 0, 0, 0)');
      }
      await shot('duties');
      await feedback.waitFor({ state: 'detached' });
      if (!baseline) assert.deepEqual(await neighbors(), before);
      assert.ok(await fits());
      console.log(`${theme} ${width}px: PASS ${JSON.stringify({ notification, calendar, duty })}`);
    } finally {
      await context.close();
    }
  }

  for (const width of [320, 390, 1280]) {
    await Promise.all(['light', 'dark'].map(theme => check(width, theme)));
  }
});
