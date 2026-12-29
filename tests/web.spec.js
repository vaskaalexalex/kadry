const { test, expect } = require('@playwright/test');
const { statSync, readFileSync } = require('node:fs');
const { resolve } = require('node:path');

const photo = (name) => resolve(__dirname, '../web/assets', name + '.jpg');
const action = (page, name, scope = 'main') => page.locator(`${scope} [data-action="${name}"]`);
const nav = (page, tab) => action(page, tab, 'nav').click();
const dialog = (page, name) => action(page, name, 'dialog');
const current = (page, name) => expect(page.locator('.preview img')).toHaveAttribute('alt', name);
const photoRatio = (locator) =>
  locator.evaluate(async (img) => {
    await img.decode();
    return img.naturalWidth / img.naturalHeight;
  });
const stored = (page) =>
  page.evaluate(() => JSON.parse(localStorage.getItem('kadry.v1:' + new URL('.', location.href).pathname)));

async function demo(page) {
  await action(page, 'demo').click();
  await current(page, 'Кадр 1.jpg');
}

async function pick(page, ...names) {
  const chooser = page.waitForEvent('filechooser');
  await action(page, 'pick').click();
  await (await chooser).setFiles(names.map(photo));
  const first = await page.locator('.preview img').getAttribute('alt');
  expect(names.map((name) => name + '.jpg')).toContain(first);
  return first;
}

// Inject a tiny little-endian APP1 into a public demo image. The time close to
// midnight should stay on its capture date even under a different device zone.
function datedPhoto(asset, name, date) {
  const jpeg = readFileSync(photo(asset));
  const exif = Buffer.concat([
    Buffer.from('ffe1004845786966000049492a0008000000', 'hex'),
    Buffer.from('010069870400010000001a00000000000000', 'hex'),
    Buffer.from('010003900200140000002c00000000000000', 'hex'),
    Buffer.from(date + ' 23:59:59\0'),
  ]);
  return {
    name,
    mimeType: 'image/jpeg',
    buffer: Buffer.concat([jpeg.subarray(0, 2), exif, jpeg.subarray(2)]),
  };
}

async function swipe(page, dx) {
  const card = page.locator('.preview');
  await card.scrollIntoViewIfNeeded();
  const { x, y, width, height } = await card.boundingBox();
  await page.mouse.move(x + width / 2, y + height / 2);
  await page.mouse.down();
  await page.mouse.move(x + width / 2 + dx, y + height / 2, { steps: 6 });
  await page.mouse.up();
}

test.beforeEach(async ({ page }) => {
  await page.goto('./');
  await expect(action(page, 'pick')).toBeVisible();
});

test('default shuffle visits each file once per pass, pauses from either home button and cycles kept photos', async ({
  page,
}) => {
  // A known shuffle allows us to check both order and continuity on resume.
  await page.evaluate(() => (Math.random = () => 0));
  await pick(page, 'coast', 'surf', 'alps');
  await current(page, 'surf.jpg');
  await action(page, 'trash').click();
  await current(page, 'alps.jpg');
  await nav(page, 'home');
  await expect(page.locator('.start h1')).toBeVisible();
  await expect(action(page, 'resume')).toHaveText('Продолжить разбор');
  await expect(action(page, 'bin')).toContainText('1');
  await action(page, 'resume').click();
  await current(page, 'alps.jpg');
  await action(page, 'undo').click();
  await current(page, 'surf.jpg');
  await action(page, 'trash').click();
  await current(page, 'alps.jpg');
  await action(page, 'keep').click();
  await current(page, 'coast.jpg');
  await page.locator('header .brand').click();
  await expect(page.locator('.start h1')).toBeVisible();
  await expect(page.locator('.intro')).toContainText('2 из 3');
  await action(page, 'resume').click();
  await current(page, 'coast.jpg');
  // Force the previous frame to the front of the next shuffle. It must move.
  await page.evaluate(() => (Math.random = () => 0.99));
  await action(page, 'keep').click();
  await current(page, 'alps.jpg');
  await expect(page.locator('.eyebrow')).toContainText('Круг 2 · 1 из 2');
  await expect(page.locator('#count')).toHaveText('1');
  await action(page, 'undo').click();
  await current(page, 'coast.jpg');
  await expect(page.locator('.eyebrow')).toContainText('3 из 3');
  await action(page, 'keep').click();
  await current(page, 'alps.jpg');
  await nav(page, 'bin');
  await expect(page.locator('.item')).toContainText('surf.jpg');
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  await current(page, 'alps.jpg');
  await action(page, 'keep').click();
  await current(page, 'coast.jpg');
  await action(page, 'keep').click();
  await current(page, 'alps.jpg');
  await expect(page.locator('.eyebrow')).toContainText('Круг 3 · 1 из 2');
  await action(page, 'exit').click();
  await dialog(page, 'finish').click();
  await expect(action(page, 'pick')).toBeVisible();
  expect(await stored(page)).toMatchObject({ deleted: 1, pending: [] });
});

test('portrait, landscape and square photos fit the frame without sidebars', async ({ page }) => {
  const files = await page.evaluate(() => {
    Math.random = () => 0.99;
    return [
      [360, 800],
      [800, 360],
      [420, 420],
    ].map(([width, height]) => {
      const canvas = document.createElement('canvas');
      canvas.width = width;
      canvas.height = height;
      canvas.getContext('2d').fillRect(0, 0, width, height);
      return { name: width + '.png', base64: canvas.toDataURL().split(',')[1] };
    });
  });
  await page.locator('#files').setInputFiles(
    files.map(({ name, base64 }) => ({ name, mimeType: 'image/png', buffer: Buffer.from(base64, 'base64') })),
  );
  const checkFrame = async () => {
    const area = await page.locator('.preview').boundingBox();
    const card = await page.locator('.frame').boundingBox();
    const image = await page.locator('.preview img').boundingBox();
    const ratio = await photoRatio(page.locator('.preview img'));
    expect(card.width).toBeCloseTo(Math.min(area.width, area.height * ratio), 0);
    expect(card.height).toBeCloseTo(Math.min(area.height, area.width / ratio), 0);
    expect(image.width).toBeCloseTo(card.width, 0);
    expect(image.height).toBeCloseTo(card.height, 0);
  };
  await current(page, '360.png');
  await checkFrame();
  await page.setViewportSize({ width: 375, height: 667 });
  await checkFrame();
  await action(page, 'view:0').click();
  const zoom = await page.locator('dialog .large').boundingBox();
  expect(zoom.width).toBeCloseTo(zoom.height * (360 / 800), 0);
  await dialog(page, 'cancel').click();
  const before = await action(page, 'keep').boundingBox();
  await swipe(page, 122);
  await current(page, '800.png');
  await checkFrame();
  expect((await action(page, 'keep').boundingBox()).y).toBeCloseTo(before.y, 0);
  await swipe(page, -122);
  await current(page, '420.png');
  await checkFrame();
});

test('series are optional below the default swipe card', async ({ page }) => {
  await page.locator('#files').setInputFiles([
    datedPhoto('alps', 'first.jpg', '2020:02:29'),
    datedPhoto('alps', 'second.jpg', '2020:02:29'),
  ]);
  await expect(action(page, 'compare')).toHaveText('Посмотреть серию · 2');
  await expect(action(page, 'accept')).toHaveCount(0);
  await expect(page.locator('dialog')).not.toBeVisible();
  await action(page, 'compare').click();
  await expect(page.locator('dialog .strip button')).toHaveCount(2);
  await dialog(page, 'cancel').last().click();
  await swipe(page, 122);
  await expect(page.locator('.eyebrow')).toContainText('2 из 2');
  await expect(action(page, 'compare')).toHaveCount(0);
  await expect(page.locator('#count')).toBeHidden();
});

test('random day starts with a series, preserves decisions across dates and never groups across days', async ({
  page,
}) => {
  await action(page, 'random').click();
  await expect(page.locator('dialog')).toContainText('только среди этих файлов');
  const chooser = page.waitForEvent('filechooser');
  await dialog(page, 'pick-day').click();
  await (
    await chooser
  ).setFiles([
    datedPhoto('surf', 'single.jpg', '2020:02:29'),
    datedPhoto('alps', 'first.jpg', '2020:02:29'),
    datedPhoto('alps', 'other-day.jpg', '2020:02:31'),
    datedPhoto('alps', 'second.jpg', '2020:02:29'),
  ]);
  const header = page.locator('.day-header');
  await expect(header).toBeVisible();
  if ((await header.innerText()).includes('Дата изменения файла')) await action(page, 'shuffle').click();
  await expect(header).toContainText('29 февраля 2020');
  await expect(header).toContainText('Дата съёмки');
  await expect(page.locator('.badge')).toContainText('2');
  await current(page, 'first.jpg');
  await action(page, 'accept').click();
  await current(page, 'single.jpg');
  await action(page, 'shuffle').click();
  await current(page, 'other-day.jpg');
  await expect(header).toContainText('Дата изменения файла');
  await expect(action(page, 'compare')).toHaveCount(0);
  await expect(action(page, 'pair')).toHaveCount(0);
  expect((await stored(page)).pending.map((item) => item.name)).toEqual(['second.jpg']);
  await action(page, 'undo').click();
  await current(page, 'first.jpg');
  await expect(page.locator('#count')).toBeHidden();
  await action(page, 'compare').click();
  await expect(page.locator('dialog .note')).toContainText('Резкость и свет');
  await page.locator('dialog [aria-pressed=false]').click();
  await dialog(page, 'choose').click();
  await current(page, 'single.jpg');
  await action(page, 'keep').click();
  await current(page, 'other-day.jpg');
  await expect(action(page, 'shuffle')).toHaveCount(0);
  await nav(page, 'bin');
  await expect(page.locator('.item')).toContainText('first.jpg');
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  await current(page, 'other-day.jpg');
  expect(await stored(page)).toMatchObject({ deleted: 1, pending: [] });
});

test('a series on a mixed-source day labels capture dates and modification dates', async ({ page }) => {
  await action(page, 'random').click();
  // Give both files a known local modification date regardless of the test runner's clock.
  await page.locator('#files').evaluate((input) => {
    input.addEventListener(
      'change',
      () => {
        const transfer = new DataTransfer();
        for (const file of input.files) {
          transfer.items.add(
            new File([file], file.name, {
              type: file.type,
              lastModified: new Date(2020, 1, 29, 12).getTime(),
            }),
          );
        }
        input.files = transfer.files;
      },
      { capture: true, once: true },
    );
  });
  const chooser = page.waitForEvent('filechooser');
  await dialog(page, 'pick-day').click();
  await (
    await chooser
  ).setFiles([
    datedPhoto('alps', 'capture.jpg', '2020:02:29'),
    datedPhoto('alps', 'fallback.jpg', '0000:00:00'),
  ]);
  await expect(page.locator('.badge')).toContainText('2');
  await expect(page.locator('.day-header')).toContainText('Даты съёмки и изменения файлов');
});

test('random-day demo supports both pair choices and undo after automatic day changes', async ({ page }) => {
  await action(page, 'random').click();
  await dialog(page, 'demo-day').click();
  const header = page.locator('.day-header');
  await expect(header).toBeVisible();
  if ((await header.innerText()).includes('сентября')) await action(page, 'shuffle').click();
  await action(page, 'pair').click();
  const pair = page.locator('dialog .pair img');
  await expect(pair).toHaveCount(2);
  for (const photo of await pair.all()) {
    const box = await photo.boundingBox();
    expect(box.height).toBeCloseTo(box.width / (await photoRatio(photo)), 0);
  }
  await expect(page.locator('dialog .pair [aria-pressed=true] svg')).toHaveCount(1);
  await dialog(page, 'both').click();
  await expect(action(page, 'accept')).toBeVisible();
  await expect(page.locator('#count')).toBeHidden();
  await action(page, 'undo').click();
  await action(page, 'pair').click();
  const recommended = await page.locator('dialog [aria-pressed=true] img').getAttribute('alt');
  await page.locator('dialog [aria-pressed=false]').click();
  await dialog(page, 'choose').click();
  await expect(action(page, 'accept')).toBeVisible();
  await nav(page, 'bin');
  await expect(page.locator('.item')).toContainText(recommended);
  expect(await stored(page)).toBeNull();
});

test('demo accepts click and keyboard decisions, ignores arrow keys in a dialog, and leaves no history', async ({
  page,
}) => {
  await demo(page);
  await expect(action(page, 'undo')).toBeDisabled();
  await action(page, 'view:0').click();
  await expect(page.locator('dialog img')).toHaveAttribute('alt', 'Кадр 1.jpg');
  await page.keyboard.press('ArrowLeft');
  await dialog(page, 'cancel').click();
  await current(page, 'Кадр 1.jpg');
  await action(page, 'trash').click();
  await current(page, 'Кадр 2.jpg');
  await expect(page.locator('#count')).toHaveText('1');
  await action(page, 'undo').click();
  await current(page, 'Кадр 1.jpg');
  await expect(page.locator('#count')).toBeHidden();
  await page.keyboard.press('ArrowRight');
  await current(page, 'Кадр 2.jpg');
  await page.keyboard.press('ArrowLeft');
  await current(page, 'Кадр 3.jpg');
  await nav(page, 'bin');
  await expect(page.locator('.item')).toContainText('Кадр 2.jpg');
  await action(page, 'confirm').click();
  await current(page, 'Кадр 3.jpg');
  await nav(page, 'stats');
  await expect(page.locator('.summary strong')).toHaveText('0');
  expect(await stored(page)).toBeNull();
});

test('short drags reset, left moves to the basket and right keeps', async ({ page }) => {
  await demo(page);
  await swipe(page, 18);
  await expect(page.locator('.preview')).toHaveCSS('transform', 'none');
  await current(page, 'Кадр 1.jpg');
  await swipe(page, -122);
  await current(page, 'Кадр 2.jpg');
  await expect(page.locator('#count')).toHaveText('1');
  await swipe(page, 122);
  await current(page, 'Кадр 3.jpg');
  await expect(page.locator('#count')).toHaveText('1');
  await action(page, 'undo').click();
  await current(page, 'Кадр 2.jpg');
  await action(page, 'undo').click();
  await current(page, 'Кадр 1.jpg');
  await expect(page.locator('#count')).toBeHidden();
});

test('a series has one recommendation, supports overriding it, and can be undone in one step', async ({
  page,
}) => {
  await demo(page);
  await action(page, 'keep').click();
  await current(page, 'Кадр 2.jpg');
  await action(page, 'keep').click();
  await current(page, 'Кадр 3.jpg');
  await expect(action(page, 'compare')).toContainText('2');
  await action(page, 'compare').click();
  const strip = page.locator('dialog .strip');
  await expect(strip.locator('button')).toHaveCount(2);
  await expect(strip.locator('svg')).toHaveCount(1);
  await expect(strip.locator('[aria-pressed=true] svg')).toHaveCount(1);
  const recommended = await strip.locator('[aria-pressed=true] img').getAttribute('alt');
  const other = strip.locator('[aria-pressed=false]');
  const chosen = await other.locator('img').getAttribute('alt');
  await other.click();
  await expect(page.locator('dialog img.large')).toHaveAttribute('alt', chosen);
  await dialog(page, 'choose').click();
  await expect(page.locator('main h2')).toHaveText('Пример разобран');
  await nav(page, 'bin');
  await expect(page.locator('.item')).toContainText(recommended);
  await nav(page, 'home');
  await expect(action(page, 'resume')).toHaveText('Итоги разбора');
  await action(page, 'resume').click();
  await action(page, 'undo').click();
  await current(page, 'Кадр 3.jpg');
  await expect(page.locator('#count')).toBeHidden();
  await action(page, 'compare').click();
  await dialog(page, 'choose').click();
  await nav(page, 'bin');
  await expect(page.locator('.item')).toContainText(chosen);
});

test('only confirmed items count, pending thumbnails survive reload and totals accumulate', async ({
  page,
}) => {
  const first = await pick(page, 'coast', 'surf');
  const second = first === 'coast.jpg' ? 'surf.jpg' : 'coast.jpg';
  await action(page, 'trash').click();
  await current(page, second);
  await action(page, 'trash').click();
  await expect(page.locator('main h2')).toHaveText('Разбор завершён');
  const pending = await stored(page);
  expect(pending.deleted).toBe(0);
  expect(pending.pending.map((item) => item.name)).toEqual(['coast.jpg', 'surf.jpg']);
  for (const item of pending.pending) {
    expect(item.thumb).toMatch(/^data:image\/jpeg;base64,/);
    expect(item.thumb.length).toBeLessThan(32000);
    expect(item).not.toHaveProperty('url');
  }
  await page.reload();
  await action(page, 'bin').click();
  await expect(page.locator('.item')).toHaveCount(2);
  await action(page, 'view:1').click();
  await expect(page.locator('dialog img')).toHaveAttribute('src', pending.pending[1].thumb);
  await dialog(page, 'cancel').click();
  await action(page, 'restore:0').click();
  await expect(page.locator('.item')).toContainText('surf.jpg');
  await action(page, 'confirm').click();
  await expect(page.locator('dialog')).toContainText('«Фото»');
  await dialog(page, 'cancel').last().click();
  await nav(page, 'stats');
  await expect(page.locator('.summary strong')).toHaveText('0');
  await nav(page, 'bin');
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  await expect(page.locator('.summary strong')).toHaveText('1');
  await expect(page.locator('#count')).toBeHidden();
  await nav(page, 'home');
  await pick(page, 'alps');
  await action(page, 'trash').click();
  await action(page, 'bin').click();
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  await expect(action(page, 'undo')).toHaveCount(0);
  await page.reload();
  await nav(page, 'stats');
  await expect(page.locator('.summary strong')).toHaveText('2');
  expect(await stored(page)).toMatchObject({
    deleted: 2,
    videos: 0,
    pending: [],
    bytes: pending.pending[1].size + statSync(photo('alps')).size,
  });
  await nav(page, 'bin');
  await expect(page.locator('main h2')).toHaveText('Корзина пуста');
});

test('decisions in a stale tab cannot overwrite confirmed history', async ({ page, context }) => {
  const other = await context.newPage();
  await other.goto('./');
  const first = await pick(other, 'surf', 'alps');
  const second = first === 'surf.jpg' ? 'alps.jpg' : 'surf.jpg';
  await pick(page, 'coast');
  await action(page, 'trash').click();
  await action(page, 'bin').click();
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  await expect.poll(async () => (await stored(other))?.deleted).toBe(1);
  await action(other, 'keep').click();
  await current(other, second);
  await expect(other.getByRole('status')).toContainText('другой вкладке');
  await action(other, 'trash').click();
  await action(other, 'bin').click();
  await action(other, 'confirm').click();
  await dialog(other, 'deleted').click();
  await expect(other.locator('.item')).toContainText(second);
  expect(await stored(other)).toMatchObject({
    deleted: 1,
    pending: [],
    bytes: statSync(photo('coast')).size,
  });
  await other.reload();
  await nav(other, 'stats');
  await expect(other.locator('.summary strong')).toHaveText('1');
});

test('a failed confirmation preserves the basket for a single successful retry', async ({ page }) => {
  await pick(page, 'coast');
  await action(page, 'trash').click();
  await action(page, 'bin').click();
  await page.evaluate(() => {
    const write = Storage.prototype.setItem;
    Storage.prototype.setItem = () => {
      Storage.prototype.setItem = write;
      throw new DOMException('Full', 'QuotaExceededError');
    };
  });
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  await expect(page.getByRole('status')).toContainText('Не удалось сохранить статистику');
  await expect(page.locator('.item')).toContainText('coast.jpg');
  expect((await stored(page)).deleted).toBe(0);
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  await expect(page.getByRole('status')).toHaveText('Статистика обновлена');
  expect(await stored(page)).toMatchObject({ deleted: 1, pending: [] });
});

test('storage quota failures warn the user and retain the current decisions in memory', async ({ page }) => {
  await page.evaluate(() => {
    Storage.prototype.setItem = () => {
      throw new DOMException('Full', 'QuotaExceededError');
    };
  });
  await pick(page, 'coast');
  await action(page, 'trash').click();
  await expect(page.getByRole('status')).toContainText('до перезагрузки');
  await nav(page, 'bin');
  await expect(page.locator('.item')).toContainText('coast.jpg');
  await action(page, 'restore:0').click();
  await expect(page.locator('#count')).toBeHidden();
  expect(await stored(page)).toBeNull();
});

test('an unreadable image does not prevent the next import', async ({ page }) => {
  await page.locator('#files').setInputFiles({
    name: 'broken.jpg',
    mimeType: 'image/jpeg',
    buffer: Buffer.from('broken'),
  });
  await expect(page.getByRole('status')).toContainText('не смог открыть');
  await pick(page, 'alps');
  await action(page, 'keep').click();
  await action(page, 'finish').click();
  await expect(action(page, 'pick')).toBeVisible();
});

test('the installed service worker serves a cold offline navigation, WASM and demo assets', async ({
  page,
  context,
  browserName,
}) => {
  test.skip(browserName !== 'chromium', 'Playwright service worker instrumentation requires Chromium');
  await page.waitForFunction(() => !!navigator.serviceWorker.controller);
  await context.setOffline(true);
  const offline = await context.newPage();
  const response = await offline.goto('./');
  expect(response.fromServiceWorker()).toBe(true);
  await demo(offline);
  await action(offline, 'keep').click();
  await current(offline, 'Кадр 2.jpg');
});

test('video decisions count separately from still photographs', async ({ page, browserName }) => {
  test.skip(browserName !== 'chromium', 'Uses Chromium video/webm capture');
  await page.evaluate(async () => {
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 64;
    const context = canvas.getContext('2d');
    const stream = canvas.captureStream(24);
    const video = new MediaRecorder(stream, { mimeType: 'video/webm;codecs=vp8' });
    const chunks = [];
    video.ondataavailable = (event) => chunks.push(event.data);
    const stopped = new Promise((resolve) => {
      video.onstop = resolve;
    });
    video.start();
    for (let i = 0; i < 10; i++) {
      context.fillStyle = 'rgb(' + i * 20 + ',100,200)';
      context.fillRect(0, 0, 64, 64);
      await new Promise((resolve) => requestAnimationFrame(resolve));
    }
    video.stop();
    await stopped;
    stream.getTracks().forEach((t) => t.stop());
    const transfer = new DataTransfer();
    transfer.items.add(new File(chunks, 'movie.webm', { type: 'video/webm' }));
    const input = document.querySelector('#files');
    input.files = transfer.files;
    input.dispatchEvent(new Event('change'));
  });
  await expect(page.locator('.preview video')).toBeVisible();
  await action(page, 'trash').click();
  await expect(action(page, 'bin')).toBeVisible();
  await nav(page, 'bin');
  await action(page, 'confirm').click();
  await dialog(page, 'deleted').click();
  expect(await stored(page)).toMatchObject({ deleted: 1, videos: 1, pending: [] });
});
