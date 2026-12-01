const assert = require('node:assert/strict');
const {test} = require('node:test');
const {createServer} = require('node:http');
const {readFile, mkdir} = require('node:fs/promises');
const {join, resolve, extname} = require('node:path');
const {chromium} = require('playwright');

test('Dark desktop presentation preserves notification reading, field focus and light/mobile layouts', async t => {
  const root = resolve(__dirname, '..');
  const config = 'window.goleszanDiscussionsConfig={url:"https://g19test.supabase.co",publishableKey:"sb_publishable_test",adminEmail:"admin@example.test","vapidPublicKey":"fixture-vapid"};';
  const types = {'.html':'text/html','.js':'application/javascript','.css':'text/css'};
  const server = createServer(async (req,res) => {
    const name = new URL(req.url,'http://localhost').pathname.slice(1) || 'index.html';
    try {
      const data = name === 'dyskusje/config.js' ? config : await readFile(join(root,name));
      res.writeHead(200, {'Content-Type': types[extname(name)] || 'application/octet-stream'}).end(data);
    } catch { res.writeHead(404).end(); }
  });
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  t.after(() => new Promise(resolve => { server.closeAllConnections(); server.close(resolve); }));
  const browser = await chromium.launch({executablePath:process.env.CHROME_PATH,args:['--no-sandbox']});
  t.after(() => browser.close());
  const context = await browser.newContext({viewport:{width:1280,height:900},serviceWorkers:'block'});
  const events = ['messages','announcements','duties'].map((category,index) => ({
    id:String(index+1),category,title:['Nowa wiadomość','Ważne ogłoszenie','Przypomnienie o sprzątaniu'][index],
    description:['Pokój nr 3 · Dyskusje','Test powiadomienia Android','Pokój nr 2 · 21–22 listopada'][index],target:category === 'messages' ? '#dyskusje' : '#calendar-title',
    createdAt:['2026-11-19T06:51:00Z','2026-11-16T07:41:00Z','2026-11-16T07:00:00Z'][index],read:index===2
  }));
  const reads = [];
  let devices = [{id:'fixture-pc',kind:'computer',current:true,createdAt:'2026-11-21T12:00:00Z'}, {id:'fixture-phone',kind:'phone',current:false,createdAt:'2026-11-21T12:00:00Z'}];
  let categories = [];
  await context.addInitScript(() => {
    localStorage.setItem('goleszan19-discussion-device','fixture-device');
    Object.defineProperty(Notification, 'permission', {value:'granted'});
    const subscription = {
      endpoint:'https://push.example.test/registered',
      toJSON:() => ({endpoint:'https://push.example.test/registered', keys:{p256dh:'fixture',auth:'fixture'}}),
      unsubscribe:async () => true,
    };
    const registration = {active:{},pushManager:{getSubscription:async () => subscription}};
    Object.defineProperty(navigator.serviceWorker, 'ready', {value:Promise.resolve(registration)});
    navigator.serviceWorker.getRegistration = async () => registration;
  });
  await context.route('https://g19test.supabase.co/**', async route => {
    const method = new URL(route.request().url()).pathname.split('/').at(-1);
    const args = route.request().postDataJSON() || {};
    let json = null;
    if (method === 'g19_notifications') json = {items:events,unread:events.filter(e=>!e.read).length};
    if (method === 'g19_notification_read') {
      reads.push(args);
      events.filter(e => args.p_categories.includes(e.category) && (args.p_id===null || e.id===args.p_id)).forEach(e=>{e.read=true;});
    }
    if (method === 'g19_chat_navigation_count') json={latest:'1',unread:0};
    if (method === 'g19_notification_preferences') json=['messages','announcements','duties'];
    if (method === 'g19_push_status') json=categories;
    if (method === 'g19_push_subscription') {
      categories=args.p_categories;
      json=true;
    }
    if (method === 'g19_my_devices') json=devices;
    if (method === 'g19_public_announcements') json=[{id:'fixture-announcement',title:'Informacja testowa',body:'Dłuższa treść ogłoszenia. '.repeat(30),publishedAt:'2026-01-01T12:00:00Z',expiresAt:null}];
    if (method === 'g19_read') json={room:2,deviceCount:1,hasOlder:false,version:'1',messages:[
      {id:'1',room:1,mine:false,vote:1,up:2,down:0,body:'Dziękujemy za posprzątanie kuchni.\nPamiętajmy o porządku w częściach wspólnych.',createdAt:'2026-11-21T12:00:00Z'},
      {id:'2',room:3,mine:false,vote:0,up:0,down:1,body:'Proszę pamiętać o opróżnieniu kosza i przetarciu blatu po gotowaniu.',createdAt:'2026-11-21T12:05:00Z'},
      {id:'3',room:2,mine:true,vote:0,up:1,down:0,body:'Zrobione, dziękujemy za przypomnienie.',createdAt:'2026-11-21T12:10:00Z'}
    ]};
    if (method === 'g19_rooms') json=[];
    return route.fulfill({json});
  });
  const page = await context.newPage();
  const errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  const base = 'http://127.0.0.1:'+server.address().port+'/';
  await page.goto(base);
  const theme = async value => {
    await page.locator('#theme-toggle').click();
    await page.locator('#theme-menu label:has(input[value="'+value+'"])').click();
    await page.keyboard.press('Escape');
  };
  await theme('dark');
  const dutiesSwitch = page.locator('[data-push-category="duties"]');
  await dutiesSwitch.click();
  await page.locator('[data-push-category="duties"][aria-checked="true"]').waitFor();
  assert.deepEqual(categories, ['duties']);
  await dutiesSwitch.click();
  await page.locator('[data-push-category="duties"][aria-checked="false"]').waitFor();
  assert.deepEqual(categories, []);
  const summary=page.locator('.cleaning-rules summary').first();
  await summary.hover();
  await page.waitForFunction(el=>getComputedStyle(el).color==='rgb(88, 221, 227)',await summary.elementHandle());
  assert.deepEqual(await summary.evaluate(el=>({
    color:getComputedStyle(el).color,arrow:getComputedStyle(el,'::before').borderTopColor,shadow:getComputedStyle(el).boxShadow
  })),{color:'rgb(88, 221, 227)',arrow:'rgb(88, 221, 227)',shadow:'none'});
  await summary.click();
  assert.equal(await summary.evaluate(el=>el.parentElement.open),true);
  assert.equal(await page.locator('#calendar-title').evaluate(el=>el.getBoundingClientRect().width),1);
  assert.equal(await page.locator('.dashboard-calendar').getAttribute('aria-labelledby'),'calendar-title');
  await page.locator('#calendar-next-date').waitFor();
  assert.equal(await page.locator('#calendar-next-room').innerText(),'Pokój nr 2');
  const output = process.env.G19_DARK_SCREENSHOTS;
  if (output) {
    await mkdir(output,{recursive:true});
    await page.locator('.dashboard-calendar').screenshot({path:join(output,'calendar-dark-desktop.png')});
  }
  await page.evaluate(()=>localStorage.setItem('cleaning-room',document.querySelector('#next-room').textContent.match(/\d+/)[0]));
  await page.reload();
  await page.locator('#calendar-next-date').waitFor();
  assert.equal(await page.locator('#calendar-next-room').innerText(),'Pokój nr 2');
  assert.equal(await page.locator('#calendar-upcoming').evaluate(el=>getComputedStyle(el).backgroundColor),'rgb(21, 61, 70)');
  assert.ok(await page.locator('#calendar-days .calendar-own').count()>=2);
  assert.deepEqual(await page.locator('#calendar-days .calendar-own').first().evaluate(el=>{
    const s=getComputedStyle(el);
    return [s.backgroundColor,s.color];
  }),['rgb(8, 109, 114)','rgb(255, 255, 255)']);
  await page.evaluate(()=>localStorage.removeItem('cleaning-room'));
  await page.reload();
  assert.match(await page.locator('#push-duties-status').innerText(),/Powiadomienia wyłączone/);
  if(output) await page.locator('.dashboard-calendar').screenshot({path:join(output,'calendar-reminder-warning.png')});
  for(const selector of ['#theme-toggle','[data-push-category="duties"]','.cleaning-rules summary','#announcements-open']) {
    const control=page.locator(selector).first();
    await control.hover();
    assert.equal(await control.evaluate(el=>getComputedStyle(el).boxShadow),'none',selector);
  }
  await page.locator('#device-list [data-kind="phone"][data-connected]').waitFor();
  assert.deepEqual(await page.locator('#device-list strong').allTextContents(), ['Komputer','Telefon']);
  devices=devices.filter(d=>d.kind==='computer').map(d=>({...d,current:true}));
  await page.evaluate(()=>dispatchEvent(new Event('online')));
  await page.locator('#device-list [data-kind="slot"]:not([data-connected])').waitFor();
  assert.equal(await page.locator('#device-list [data-kind="slot"] strong').innerText(),'Drugie urządzenie');
  await page.reload();
  await page.locator('#device-list [data-kind="slot"]:not([data-connected])').waitFor();
  if(output) await page.locator('#device-list').screenshot({path:join(output,'devices-dark-desktop.png')});
  const badgeStyle = selector => page.locator(selector).evaluate(el => {
    const css = getComputedStyle(el);
    return [css.color, css.backgroundColor, css.borderRadius, css.borderTopWidth, css.fontSize];
  });
  const deviceBadgeStyle = await badgeStyle('#device-room');
  assert.deepEqual(deviceBadgeStyle.slice(0,4), ['rgb(180, 238, 238)', 'rgb(23, 67, 74)', '10px', '0px']);
  assert.equal(await page.locator('#device-room use').getAttribute('href'), '#g19-door-open-icon');
  await page.locator('#announcements-open').click();
  await page.locator('#hidden-announcements-list button').waitFor();
  assert.equal(await page.locator('.announcement-list-icon').evaluate(el=>el.getBoundingClientRect().width),0);
  if(output) await page.locator('#announcements-panel').screenshot({path:join(output,'announcements-dark-desktop.png')});
  await page.locator('#hidden-announcements-list button').click();
  assert.equal(await page.locator('#ogloszenie-fixture-announcement').isVisible(),true);
  await page.goto(base);
  await page.locator('#notification-open').click();
  const panel = page.locator('#notification-panel');
  await panel.locator('#notification-list li').nth(2).waitFor();
  assert.equal(await panel.locator('.notification-category-icon').count(),3);
  assert.equal(await panel.evaluate(el=>Math.round(el.getBoundingClientRect().width)),540);
  const dimensions = await panel.evaluate(el => {
    const root = document.documentElement;
    const measure = () => [el, ...el.querySelectorAll('#notification-title, #notification-list, .modal-close')]
      .map(item => {
        const box = item.getBoundingClientRect();
        return [box.x, box.y, box.width, box.height];
      });
    const dark = measure();
    root.dataset.theme = 'light';
    const light = measure();
    root.dataset.theme = 'dark';
    return [dark, light];
  });
  assert.deepEqual(dimensions[0], dimensions[1]);
  assert.equal(await panel.locator('#notification-list a').first().evaluate(el=>getComputedStyle(el).paddingTop),'12px');
  await panel.locator('#notification-list a').first().hover();
  assert.equal(await panel.locator('#notification-list a').first().evaluate(el=>getComputedStyle(el).boxShadow),'none');
  assert.equal(await panel.locator('a[data-unread]').count(),2);
  assert.equal(await panel.locator('.notification-unread-dot').evaluateAll(dots=>dots.filter(e=>getComputedStyle(e).display!=='none').length),0);
  assert.equal(await panel.locator('a[data-unread]').first().evaluate(el=>getComputedStyle(el,'::before').width),'7px');
  if (output) await panel.screenshot({path:join(output,'notifications-dark-desktop.png')});
  const readAll = panel.locator('#notification-read-all');
  await readAll.hover();
  for (const theme of ['light', 'dark']) {
    await page.evaluate(theme => { document.documentElement.dataset.theme = theme; }, theme);
    assert.deepEqual(await readAll.evaluate(el => {
      const css = getComputedStyle(el);
      return [css.boxShadow, css.filter, css.backgroundColor, css.borderTopWidth, css.textDecorationLine];
    }), ['none', 'none', 'rgba(0, 0, 0, 0)', '0px', 'underline'], theme);
  }
  await readAll.click();
  await page.waitForFunction(()=>document.querySelector('#notification-count').hidden);
  assert.equal(reads.length,1);
  assert.equal(await panel.locator('a[data-unread]').count(),0);
  if(output) await panel.screenshot({path:join(output,'notifications-all-read.png')});
  assert.equal(await panel.locator('.notification-unread-dot').evaluateAll(dots=>dots.filter(e=>getComputedStyle(e).display!=='none').length),0);
  await panel.getByRole('button',{name:'Zamknij powiadomienia'}).click();
  await page.locator('#chat-open').click();
  await page.locator('.discussion-message').first().waitFor();
  assert.deepEqual(await badgeStyle('#discussion-room'), deviceBadgeStyle);
  assert.equal(await page.locator('#discussion-room use').getAttribute('href'), '#g19-door-open-icon');
  if(output) await page.locator('.discussion-heading').screenshot({path:join(output,'room-badge-dark-desktop.png')});
  assert.equal(await page.locator('#discussion-view').evaluate(el=>Math.round(el.getBoundingClientRect().width)),1080);
  assert.equal(await page.locator('.discussion-avatar use').first().getAttribute('href'),'#g19-person-icon');
  assert.equal(await page.locator('.discussion-message').first().evaluate(el=>getComputedStyle(el).borderRadius),'10px');
  assert.equal(await page.locator('[data-reaction="1"]').first().evaluate(el=>getComputedStyle(el).color),'rgb(177, 244, 246)');
  await page.locator('#discussion-body').focus();
  const composer=page.locator('#discussion-compose');
  assert.deepEqual(await composer.evaluate(el=>{
    const s=getComputedStyle(el);
    return [s.borderTopWidth,s.borderTopColor,s.outlineStyle];
  }),['1px','rgb(40, 80, 93)','solid']);
  assert.equal(await composer.evaluate(el=>el.offsetHeight),50);
  assert.equal(await page.locator('#discussion-body').evaluate(el=>getComputedStyle(el).borderWidth),'0px');
  assert.equal(await page.locator('.discussion-send-icon').isVisible(),true);
  assert.equal(await page.locator('#discussion-send').isDisabled(),true);
  assert.equal(await page.locator('#discussion-send').evaluate(el=>getComputedStyle(el).backgroundColor),'rgb(49, 87, 92)');
  await page.locator('#discussion-body').fill('Tekst wyłącznie lokalnego testu');
  assert.equal(await page.locator('#discussion-send').evaluate(el=>getComputedStyle(el).backgroundColor),'rgb(36, 127, 136)');
  assert.equal(await page.locator('#discussion-compose').evaluate(el=>getComputedStyle(el).borderRadius),'12px');
  assert.equal(await page.locator('#discussion-body').evaluate(el=>getComputedStyle(el).borderTopWidth),'0px');
  await page.locator('#discussion-title').click();
  assert.equal(await page.locator('.discussion-subtitle').count(),0);
  if (output) await page.locator('#discussion-view').screenshot({path:join(output,'discussion-dark-desktop.png')});
  for (const width of [320, 390, 1280]) {
    await page.setViewportSize({width,height:900});
    const samples = [];
    for (const mode of ['light', 'dark']) {
      await page.goto(base);
      await theme(mode);
      await page.locator('#calendar-next-date').waitFor();
      assert.equal(await page.locator('#calendar-next-room').innerText(),'Pokój nr 2');
      const schedule = await page.locator('#harmonogram').boundingBox();
      await page.locator('#chat-open').click();
      await page.locator('.discussion-message').first().waitFor();
      const frame = page.locator('#discussion-view > .discussion-panel');
      const geometry = await frame.evaluate(el => {
        const rect = el.getBoundingClientRect();
        const view = el.parentElement.getBoundingClientRect();
        const history = el.querySelector('.discussion-history');
        const message = history.querySelector('.discussion-message');
        const copies = Array.from({length: 20}, () => message.cloneNode(true));
        history.append(...copies);
        const result = {
          frame: rect.width, parent: view.width, left: rect.left, right: innerWidth - rect.right,
          viewport: [innerWidth, innerHeight, devicePixelRatio, visualViewport.scale],
          overflow: document.documentElement.scrollWidth > innerWidth,
          messagesScroll: history.scrollHeight > history.clientHeight,
          messagesFit: history.scrollWidth <= history.clientWidth,
          composerFit: el.querySelector('#discussion-compose').getBoundingClientRect().right <= rect.right,
        };
        copies.forEach(copy => copy.remove());
        return result;
      });
      assert.equal(geometry.frame, schedule.width);
      assert.equal(geometry.parent, schedule.width);
      assert.equal(geometry.left, schedule.x);
      assert.equal(geometry.overflow, false);
      assert.ok(geometry.messagesScroll && geometry.messagesFit && geometry.composerFit);
      assert.equal(await page.locator('#discussion-room use').getAttribute('href'),'#g19-door-open-icon');
      assert.equal(await page.locator('.discussion-avatar').first().isVisible(),true);
      if (output) await frame.screenshot({path:join(output,`discussion-${mode}-${width}.png`)});
      samples.push(geometry);
      console.log(`Dyskusje ${mode} ${width}px: ${JSON.stringify(geometry)}`);
    }
    assert.deepEqual(samples[0], samples[1]);
  }
  assert.deepEqual(errors,[]);
});
