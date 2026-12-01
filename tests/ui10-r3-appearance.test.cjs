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
    const releasedRooms = [];
    const sentReminders = [];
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
        if (endpoint === 'g19_web_admin_release') releasedRooms.push(route.request().postDataJSON());
        if (endpoint === 'g19_web_admin_send_duty') {
          const args = route.request().postDataJSON();
          sentReminders.push(args);
          return route.fulfill({json:{status:'sent',requestId:args.p_request_id,sent:1,total:1},
            headers:{'Access-Control-Allow-Origin':'*'}});
        }
        const responses = {
          token: { access_token: 'fixture-admin', expires_in: 3600 },
          g19_web_admin_rooms: [1, 2, 3, 4].map(room => {
            const occupied = room === 2 && !releasedRooms.length;
            return {room, generation:3, occupied, devices:occupied ? [{id:'fixture-device', kind:'computer'}] : []};
          }),
          g19_my_devices: [{id: 'fixture-device', kind: 'computer', current: true}],
          g19_read: {room: 1, version: 1, deviceCount: 1, messages: []},
          g19_rooms: [1, 2, 3, 4].map(room => ({ room, occupied: false })),
        };
        return route.fulfill({ json: responses[endpoint] ?? [], headers: { 'Access-Control-Allow-Origin': '*' } });
      });
      const page = await context.newPage();
      page.setDefaultTimeout(7000);
      const shot = async name => {
        if (screenshots) {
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
      const red = 'rgb(212, 68, 85)';
      const white = 'rgb(255, 255, 255)';
      const dark = theme === 'dark';
      const redText = dark ? 'rgb(255, 98, 132)' : red;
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
        const switchStyles = await page.locator('.push-switch').evaluateAll(switches => switches.map(el => {
          const saved = el.getAttribute('aria-checked');
          const styles = ['true', 'false'].map(state => {
            el.setAttribute('aria-checked', state);
            const track = getComputedStyle(el, '::before');
            const knob = getComputedStyle(el, '::after');
            const label = getComputedStyle(el.querySelector('.push-state') || document.getElementById(el.getAttribute('aria-describedby')));
            return { fill: track.backgroundColor, border: track.borderTopColor, width: track.width,
              knob: knob.backgroundColor, knobWidth: knob.width, labelBackground: label.backgroundColor };
          });
          el.setAttribute('aria-checked', saved);
          return styles;
        }));
        const tracks = switchStyles[0];
        assert.equal(switchStyles.length, 3);
        for (const item of switchStyles) assert.deepEqual(item, tracks);
        assert.notEqual(tracks[0].fill, red);
        assert.equal(tracks[0].fill, tracks[0].border);
        assert.equal(tracks[1].fill, red);
        for (const track of tracks) {
          assert.equal(track.fill, track.border);
          assert.equal(track.knob, 'rgb(255, 255, 255)');
          assert.equal(track.labelBackground, 'rgba(0, 0, 0, 0)');
        }
        const dialogs = ['#notification-panel', '#announcements-panel', '#shortcut-help', '#admin-confirm'];
        for (const [index, selector] of dialogs.entries()) {
          const dialog = page.locator(selector);
          const sizes = await dialog.evaluate((el, theme) => {
            const root = document.documentElement;
            const initial = root.dataset.theme;
            el.showModal();
            const dimensions = () => {
              const box = el.getBoundingClientRect();
              const geometry = [box.x, box.y, box.width, box.height];
              for (const part of el.querySelectorAll('h2, .modal-close, .empty-state-icon')) {
                const box = part.getBoundingClientRect();
                const style = getComputedStyle(part);
                geometry.push(box.x, box.y, box.width, box.height, style.fontSize);
              }
              return geometry;
            };
            const first = dimensions();
            root.dataset.theme = theme === 'dark' ? 'light' : 'dark';
            const second = dimensions();
            root.dataset.theme = initial;
            return [first, second, el.scrollWidth <= el.clientWidth];
          }, theme);
          assert.deepEqual(sizes[0], sizes[1], selector);
          if (selector === '#notification-panel') {
            const expected = Math.min(32, Math.max(21.6, width * .056));
            assert.ok(Math.abs(parseFloat(await css(selector + ' h2', 'fontSize')) - expected) < .02);
          } else if (index < 3) {
            assert.equal(await css(selector + ' h2', 'fontSize'), announcementTitleSize);
          }
          if (index < 2) assert.equal(await css(selector + ' .empty-state strong', 'fontSize'), '18px');
          assert.equal(sizes[2], true, selector);
          if (screenshots) await dialog.screenshot({path: join(screenshots, `dialog-${index}-${theme}-${width}.png`)});
          await dialog.evaluate(el => el.close());
        }
        await page.locator('#announcements-open').click();
      }
      assert.deepEqual(notification, {
        track: baseline ? 'rgb(212, 68, 84)' : red,
        label: baseline ? (dark ? 'rgb(255, 164, 174)' : 'rgb(161, 42, 54)') : redText,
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
            numberBackground: number.backgroundColor,
            mark: number.textDecorationLine,
          };
        });
        const holidayStyle = await appearance(holiday);
        const missedStyle = await appearance(missedDuty);
        const combinedStyle = await appearance(combined);
        assert.equal(holidayStyle.number, dark ? 'rgb(255, 223, 121)' : 'rgb(237, 196, 73)');
        assert.equal(missedStyle.fill, red);
        assert.equal(await css('.legend-missed', 'backgroundColor'), red);
        assert.equal(combinedStyle.fill, missedStyle.fill);
        assert.notEqual(holidayStyle.fill, missedStyle.fill);
        assert.equal(missedStyle.mark, 'none');
        assert.equal(holidayStyle.mark, 'none');
        assert.equal(combinedStyle.mark, 'underline');
        assert.equal(missedStyle.number, white);
        assert.equal(combinedStyle.number, white);
        assert.equal(holidayStyle.numberBackground, 'rgba(0, 0, 0, 0)');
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
      if (!baseline) {
        await page.evaluate(() => missed.clear());
        await page.locator('#calendar-prev').click();
        const adjacent = page.locator(`#calendar-days .calendar-adjacent.calendar-holiday[data-date="${Date.parse('2026-11-01')}"] .calendar-number`);
        assert.equal(await adjacent.evaluate(el => getComputedStyle(el).color), dark ? 'rgb(255, 223, 121)' : 'rgb(237, 196, 73)');
        assert.equal(await adjacent.evaluate(el => getComputedStyle(el).backgroundColor), 'rgba(0, 0, 0, 0)');
        await page.locator('#calendar-next-month').click();
      }
      if (!baseline) {
        await page.evaluate(() => localStorage.setItem('goleszan19-discussion-device', 'fixture-device'));
        await page.reload();
        const verifyRoomBadge = async (selector, name) => {
          const badge = page.locator(selector);
          await badge.waitFor();
          assert.equal(await badge.textContent(), 'Pokój nr 1');
          assert.equal(await badge.locator('use').getAttribute('href'), '#g19-door-open-icon');
          assert.equal(await css(selector, 'backgroundColor'), dark ? 'rgb(23, 67, 74)' : 'rgb(220, 239, 235)');
          assert.equal(await css(selector, 'color'), dark ? 'rgb(180, 238, 238)' : 'rgb(23, 107, 112)');
          assert.equal(await css(selector, 'borderTopWidth'), '0px');
          assert.equal(await css(selector, 'borderRadius'), '10px');
          assert.ok(await fits());
          const heading = badge.locator('..').locator('h1, h2');
          const aligned = await badge.evaluate(el => {
            const title = el.parentElement.querySelector('h1, h2').getBoundingClientRect();
            const badge = el.getBoundingClientRect();
            return badge.left >= title.right && badge.top < title.bottom && badge.bottom > title.top;
          });
          assert.ok(aligned, `${name}: badge stays beside the heading at ${width}px in ${theme}`);
          if (screenshots) {
            await heading.blur();
            await badge.locator('..').screenshot({path: join(screenshots, `room-${name}-${theme}-${width}.png`)});
          }
        };
        await verifyRoomBadge('#device-room', 'devices');
        await page.locator('#chat-open').click();
        await verifyRoomBadge('#discussion-room', 'discussion');
      }
      await page.goto('http://localhost/#administracja');
      await page.getByLabel('Hasło').fill('fixture-password');
      await page.getByRole('button', { name: 'Zaloguj się' }).click();
      if (!baseline) {
        await page.getByRole('button', {name: /Pokój nr 2/}).click();
        const release = page.getByRole('button', {name:'Zwolnij pokój', exact:true});
        const releaseBorder = () => release.evaluate(el => getComputedStyle(el).borderTopColor);
        const normalBorder = await releaseBorder();
        const releaseColor = () => release.evaluate(el => getComputedStyle(el).color);
        const normalColor = await releaseColor();
        if (dark) assert.equal(normalColor, white);
        assert.notEqual(normalBorder, red);
        await release.hover();
        await release.evaluate(el => Promise.all(el.getAnimations().map(animation => animation.finished)));
        assert.equal(await releaseBorder(), red);
        assert.equal(await releaseColor(), normalColor);
        if (screenshots) await release.screenshot({path: join(screenshots, `release-${theme}-${width}.png`)});
        await page.locator('#admin-title').hover();
        await release.evaluate(el => Promise.all(el.getAnimations().map(animation => animation.finished)));
        assert.equal(await releaseBorder(), normalBorder);
        assert.equal(await release.locator('svg').evaluate(el => getComputedStyle(el).stroke), normalColor);
        await page.getByRole('button', {name:'Odłącz urządzenie: Komputer 1'}).click();
        const dialog = page.locator('#admin-confirm');
        const cancel = dialog.getByRole('button', {name:'Anuluj'});
        const revoke = dialog.getByRole('button', {name:'Odłącz urządzenie'});
        const style = locator => locator.evaluate(el => {
          const css = getComputedStyle(el);
          return [css.borderTopColor, css.borderTopWidth, css.backgroundColor, css.color];
        });
        const normal = await style(revoke);
        assert.notEqual(normal[0], red);
        assert.equal(normal[1], (await style(cancel))[1]);
        await revoke.hover();
        await revoke.evaluate(el => Promise.all(el.getAnimations().map(animation => animation.finished)));
        assert.deepEqual(await style(revoke), [red, ...normal.slice(1)]);
        if (screenshots) await dialog.screenshot({path: join(screenshots, `admin-detach-${theme}-${width}.png`)});
        await cancel.hover();
        await cancel.evaluate(el => Promise.all(el.getAnimations().map(animation => animation.finished)));
        assert.notEqual((await style(cancel))[0], red);
        await cancel.click();
        await release.click();
        await dialog.getByRole('button', {name:'Zwolnij pokój', exact:true}).click();
        await dialog.waitFor({state:'hidden'});
        assert.deepEqual(releasedRooms, [{p_room:2, p_generation:3, p_devices:['fixture-device']}]);
        const rooms = page.locator('.admin-overview');
        const freed = rooms.filter({hasText:'Pokój nr 2'});
        await freed.getByText('Wolny', {exact:true}).waitFor();
        assert.equal(await rooms.count(), 4);
        assert.equal(await freed.locator('.admin-count').textContent(), '0 urządzeń');
      }
      await page.locator('#admin-sections [data-section=duties]').click();
      const missed = page.locator('#admin-duty-missed');
      const switchStyle = () => missed.evaluate(el => {
        const track = getComputedStyle(el);
        const knob = getComputedStyle(el, '::after');
        return [track.backgroundColor, track.borderTopColor, track.boxShadow, knob.backgroundColor];
      });
      if (!baseline) {
        const [fill, edge, shadow, knob] = await switchStyle();
        assert.equal(fill, edge);
        assert.notEqual(fill, red);
        assert.match(shadow, /inset/);
        assert.equal(knob, white);
      }
      await missed.check();
      if (!baseline) {
        const [fill, edge, shadow, knob] = await switchStyle();
        assert.equal(fill, red);
        assert.equal(edge, red);
        assert.match(shadow, /inset/);
        assert.equal(knob, white);
        for (const selector of ['#admin-duty-missed + span', '#admin-duty-preview-status']) {
          assert.equal(await css(selector, 'backgroundColor'), 'rgba(0, 0, 0, 0)');
          assert.equal(await css(selector, 'color'), redText);
        }
      }
      assert.equal(await page.locator('#admin-duty-preview-status').textContent(), 'Niewykonany');
      const duty = await page.evaluate(() => ({
        checkbox: getComputedStyle(document.getElementById('admin-duty-missed')).backgroundColor,
        text: getComputedStyle(document.getElementById('admin-duty-preview-status')).color,
        icon: getComputedStyle(document.querySelector('#admin-duty-preview-status').parentElement.querySelector('svg')).color,
      }));
      assert.deepEqual(duty, {
        checkbox: baseline ? 'rgb(194, 36, 49)' : red,
        text: baseline ? (dark ? 'rgb(255, 157, 167)' : 'rgb(185, 35, 48)') : redText,
        icon: baseline ? (dark ? 'rgb(255, 157, 167)' : 'rgb(185, 35, 48)') : red,
      });
      if (!baseline) {
        await page.locator('#admin-duty-send').click();
        const dialog = page.getByRole('dialog', {name:'Wyślij przypomnienie?'});
        const send = dialog.getByRole('button', {name:'Wyślij', exact:true});
        const cancel = dialog.getByRole('button', {name:'Anuluj'});
        const palette = locator => locator.evaluate(el => {
          const s = getComputedStyle(el);
          return [s.backgroundColor, s.borderTopColor, s.boxShadow];
        });
        const settle = locator => locator.evaluate(el => Promise.all(el.getAnimations().map(a => a.finished)));
        await page.mouse.move(0, 0);
        const normal = await palette(send);
        assert.deepEqual(normal, await palette(cancel));
        assert.equal(normal[2], 'none');
        assert.ok(await cancel.evaluate(el => document.activeElement === el));
        if (screenshots) await dialog.screenshot({path: join(screenshots, `send-normal-${theme}-${width}.png`)});
        await send.hover();
        await settle(send);
        const hovered = await palette(send);
        assert.notEqual(hovered[0], normal[0]);
        if (screenshots) await dialog.screenshot({path: join(screenshots, `send-hover-${theme}-${width}.png`)});
        await page.mouse.down();
        await settle(send);
        assert.notEqual((await palette(send))[0], hovered[0]);
        await page.mouse.move(0, 0);
        await page.mouse.up();
        await settle(send);
        assert.deepEqual(await palette(send), normal);
        assert.equal(sentReminders.length, 0);
        await send.evaluate(el => { el.disabled = true; });
        await send.hover({force:true});
        await settle(send);
        assert.notEqual((await palette(send))[0], hovered[0]);
        await send.evaluate(el => { el.disabled = false; });
        await page.mouse.move(0, 0);
        await cancel.focus();
        await page.keyboard.press('Tab');
        await settle(send);
        assert.ok(await send.evaluate(el => el.matches(':focus-visible')));
        assert.equal(await send.evaluate(el => getComputedStyle(el).outlineStyle), 'solid');
        assert.equal((await palette(send))[0], normal[0]);
        await page.keyboard.press('Enter');
        await dialog.waitFor({state:'hidden'});
        await page.getByText('Usługa push przyjęła wszystkie powiadomienia.').first().waitFor();
        assert.equal(sentReminders.length, 1);
        assert.match(sentReminders[0].p_request_id, /^[0-9a-f-]{36}$/);
      }
      const button = page.locator('#admin-refresh');
      const neighbors = () => Promise.all(['#admin-title', '#admin-refresh', '#admin-logout', '#admin-sections']
        .map(selector => page.locator(selector).evaluate(el => {
          const {x, y, width, height} = el.getBoundingClientRect();
          return {x: x + scrollX, y: y + scrollY, width, height};
        })));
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
      if (screenshots && !baseline) await page.locator('#admin-duties').screenshot({path: join(screenshots, `duty-status-${theme}-${width}.png`)});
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
