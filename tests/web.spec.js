const { test, expect } = require('@playwright/test');
const { statSync } = require('node:fs');
const { resolve } = require('node:path');

const photo = (name) => resolve(__dirname, '../web/assets', name + '.jpg');
const action = (page, name, scope = 'main') => page.locator(`${scope} [data-action="${name}"]`);
const nav = (page, tab) => action(page, tab, 'nav').click();
const dialog = (page, name) => action(page, name, 'dialog');
const current = (page, name) => expect(page.locator('.preview img')).toHaveAttribute('alt', name);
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
  await current(page, names[0] + '.jpg');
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
  await pick(page, 'coast', 'surf');
  await action(page, 'trash').click();
  await current(page, 'surf.jpg');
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
    bytes: statSync(photo('surf')).size + statSync(photo('alps')).size,
  });
  await nav(page, 'bin');
  await expect(page.locator('main h2')).toHaveText('Корзина пуста');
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
