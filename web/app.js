import { icon } from './icons.js';
import { examples, inspect } from './media.js';
import { dayLabel, fileDay } from './days.js';

const $ = (selector) => document.querySelector(selector);
const main = $('#main');
const sheet = $('#sheet');
const picker = $('#files');
for (const el of document.querySelectorAll('i[data-icon]')) el.outerHTML = icon(el.dataset.icon);
const welcome = main.innerHTML;
const key = 'kadry.v1:' + new URL('.', location.href).pathname;
const text = (s) => String(s).replace(/[&<>"']/g, (ch) => '&#' + ch.charCodeAt(0) + ';');
const mb = (bytes) => (bytes / (1024 * 1024)).toLocaleString('ru', { maximumFractionDigits: 1 }) + ' МБ';
const btn = (act, label, cls = 'primary', ico = '') =>
  `<button class="${cls}" data-action="${act}">${ico ? icon(ico) : ''}${label}</button>`;
const circle = (act, label, ico) =>
  `<button class="circle" aria-label="${label}" data-action="${act}">${icon(ico)}</button>`;
let engine,
  items = [],
  demo = false,
  loading = false,
  cancelled = false,
  moving = false;
let tab = 'home',
  timer,
  selection;
let day = 0,
  current,
  pair;
let order = [],
  previousOrder,
  pass = 1;
let totals = { deleted: 0, videos: 0, bytes: 0, pending: [] };
let savedHistory;
let stale = false;
try {
  const raw = localStorage.getItem(key);
  const prior = JSON.parse(raw);
  if (prior) totals = prior;
  savedHistory = raw;
} catch {
  toast('Нет доступа к истории. Проверьте настройки браузера.');
}

const state = (i) => engine.kad_state(i);
const indices = () => items.map((_, i) => i);
const marked = () => indices().filter((i) => state(i) === 2);
const bin = () => (items.length ? marked().map((i) => ({ ...items[i], i })) : totals.pending);

function toast(message) {
  const el = $('#toast');
  clearTimeout(timer);
  el.textContent = message;
  el.hidden = false;
  timer = setTimeout(() => (el.hidden = true), 4000);
}
function writeHistory(next, failureMessage) {
  try {
    const raw = JSON.stringify(next);
    if (stale || localStorage.getItem(key) !== savedHistory) {
      stale = true;
      toast('История изменилась в другой вкладке. Сохранение остановлено. Обновите страницу.');
      return false;
    }
    localStorage.setItem(key, raw);
    savedHistory = raw;
    return true;
  } catch {
    toast(failureMessage);
    return false;
  }
}
function modal(title, content) {
  sheet.innerHTML = `<section class="sheet"><div class="row"><h2 id="modal-title">${title}</h2>${circle('cancel', 'Закрыть', 'close')}</div>${content}</section>`;
  if (!sheet.open) sheet.showModal();
  sheet.scrollTop = 0;
}
function empty(ico, title, message, buttons) {
  return `<section class="empty"><div class="medallion">${icon(ico)}</div><h2>${title}</h2><p>${message}</p><div class="actions">${buttons}</div></section>`;
}
function release() {
  for (const item of items) URL.revokeObjectURL(item.url);
  engine?.kad_reset();
  items = [];
  demo = false;
  day = 0;
  pair = null;
  order = [];
  previousOrder = null;
  pass = 1;
}
function finish() {
  release();
  render('home');
}

// Shuffle indexes only. File URLs, Rust analysis and basket entries stay valid.
function shuffle(cards) {
  for (let i = cards.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [cards[i], cards[j]] = [cards[j], cards[i]];
  }
  return cards;
}

async function start(files, daily = false) {
  if (files && (!files.length || files.length > 200)) {
    if (files.length) toast('Выберите до 200 файлов за один раз.');
    return;
  }
  if (loading || items.length || totals.pending.length) return;
  loading = true;
  cancelled = false;
  demo = !files;
  main.innerHTML = empty(
    'cards',
    'Ищем похожие кадры',
    'Анализируем снимки на устройстве.',
    `<progress value="0" aria-label="Анализ фотографий"></progress>${btn('stop', 'Отменить', 'link')}`,
  );
  const progress = $('progress');
  try {
    if (!engine) {
      const result = await WebAssembly.instantiate(await (await fetch('./kadry.wasm')).arrayBuffer());
      engine = result.instance.exports;
    }
    engine.kad_reset();
    const batch = files || (await examples());
    progress.max = batch.length;
    for (const file of batch) {
      if (cancelled) break;
      const date = !daily
        ? {}
        : demo
          ? { day: batch.indexOf(file) < 2 ? 20250813 : 20250902, source: 'Пример' }
          : await fileDay(file);
      const item = await inspect(file, engine, date.day);
      if (item) items.push({ ...item, ...date });
      progress.value++;
    }
    if (cancelled || !items.length) {
      if (!cancelled) toast('Браузер не смог открыть файлы. Попробуйте JPEG, PNG или MP4.');
      release();
    } else {
      if (items.length < batch.length) toast(`Пропущено недоступных файлов: ${batch.length - items.length}`);
      engine.kad_prepare();
      order = indices();
      if (daily) day = random(remainingDays());
      else if (!demo) shuffle(order);
    }
  } catch {
    release();
    toast('Не удалось начать разбор. Обновите страницу и попробуйте ещё раз.');
  } finally {
    loading = false;
    render(items.length ? 'review' : 'home');
  }
}

function random(values) {
  return values[Math.floor(Math.random() * values.length)];
}
function remainingDays() {
  return [
    ...new Set(
      indices()
        .filter((i) => state(i) === 0)
        .map((i) => items[i].day),
    ),
  ];
}
function series(i = current) {
  const group = engine.kad_group(i);
  return group ? indices().filter((j) => state(j) === 0 && engine.kad_group(j) === group) : [];
}
function nextCard() {
  if (!day) return order.find((i) => state(i) === 0) ?? items.length;
  const days = remainingDays();
  if (!days.length) return items.length;
  if (!days.includes(day)) day = random(days);
  const pending = indices().filter((i) => items[i].day === day && state(i) === 0);
  for (const i of pending) {
    const group = series(i);
    if (group.length > 1) return best(group);
  }
  return pending[0];
}
function partners() {
  return indices().filter(
    (i) => i !== current && state(i) === 0 && !items[i].video && items[i].day === day && series(i).length < 2,
  );
}
function best(group) {
  return (
    group.find((j) => engine.kad_best(j)) ??
    group.reduce((a, b) => (engine.kad_score(b) > engine.kad_score(a) ? b : a))
  );
}
function media({ video, url, name, thumb, ratio }, cls = '') {
  if (!url && !thumb) return icon('play');
  // Saved basket thumbnails are always square.
  const attrs = cls ? `class="${cls}" style="--ratio:${url ? ratio : 1}"` : '';
  if (video && url) return `<video ${attrs} controls playsinline preload="metadata" src="${url}"></video>`;
  return `<img ${attrs} draggable="false" alt="${text(name)}" src="${url || thumb}">`;
}
function dayHeader(item, ready) {
  const more = remainingDays().length > 1;
  const mixed = items.some((other) => other.day === day && other.source !== item.source);
  return `<div class="row day-header"><div>
    <h2>${dayLabel(day)}</h2><span>${mixed ? 'Даты съёмки и изменения файлов' : item.source}</span></div>
    ${more ? btn('shuffle', 'Другой день', 'link', 'shuffle') : ''}
    ${circle('exit', 'Завершить', 'close')}</div>
    <div class="row day-progress"><progress max="${items.length}" value="${ready}" aria-label="Разобрано"></progress>
    <span>${ready + 1} из ${items.length}</span></div>`;
}
function recommendation() {
  return `<div class="recommend">
    <div class="row">${btn('compare', 'Сравнить', 'link', 'cards')}${btn('accept', 'Оставить лучший', 'primary')}</div>
    <p>Остальные кадры серии попадут в корзину.</p>
  </div>`;
}
function deckTitle() {
  if (demo) return 'Пример';
  if (day) return 'Случайный день';
  return pass === 1 ? 'Случайные кадры' : `Круг ${pass}`;
}
function home() {
  main.innerHTML = welcome;
  const intro = $('.intro p');
  const actions = $('.intro .actions');
  if (loading) {
    intro.textContent = 'Отменяем загрузку…';
    actions.innerHTML = '';
  } else if (items.length) {
    const left = order.filter((i) => state(i) === 0).length;
    const n = marked().length;
    intro.textContent = `${deckTitle()} · Разобрано ${order.length - left} из ${order.length}`;
    actions.innerHTML =
      btn('resume', left ? 'Продолжить разбор' : 'Итоги разбора', 'primary', 'cards') +
      (n ? btn('bin', `Проверить корзину · ${n}`, 'shuffle', 'trash') : '') +
      (demo || !n ? btn('exit', 'Завершить разбор', 'link') : '');
  } else if (totals.pending.length) {
    intro.textContent = 'Проверьте прошлый отбор перед новым разбором. Оригиналы в «Фото» не изменились.';
    actions.innerHTML = btn('bin', `Проверить корзину · ${totals.pending.length}`, 'primary', 'trash');
  }
}
function review() {
  current = nextCard();
  const i = current;
  if (i >= items.length) {
    const n = marked().length;
    const kept = indices().filter((j) => state(j) === 1).length;
    return empty(
      'check',
      demo ? 'Пример разобран' : 'Разбор завершён',
      `Оставлено ${kept} · В корзине ${n}` + (demo ? '<br>Пример не влияет на статистику.' : ''),
      (n ? btn('bin', 'Проверить корзину') : btn('finish', 'Готово')) +
        (engine.kad_can_undo() ? btn('undo', 'Отменить последнее', 'link', 'undo') : '') +
        (demo && n ? btn('finish', 'Выйти из примера', 'link') : ''),
    );
  }
  const item = items[i];
  const group = series();
  const suggest = day && group.length > 1;
  const canPair = day && !suggest && !item.video && partners().length;
  const ready = order.filter((j) => state(j) !== 0).length;
  const control = (act, label, cls, ico, disabled = '') =>
    `<button class="control" data-action="${act}" ${disabled}><span class="circle ${cls}">${icon(ico)}</span>${label}</button>`;
  return `<section class="deck${day ? ' daily' : ''}${suggest ? ' suggested' : ''}">
    ${
      day
        ? dayHeader(item, ready)
        : `<div class="row"><span class="eyebrow">${deckTitle()} · ${ready + 1} из ${order.length}</span>${btn('exit', 'Завершить', 'link')}</div>
    <progress max="${order.length}" value="${ready}" aria-label="Разобрано"></progress>`
    }
    <div class="preview">
      <div class="frame" style="--ratio:${item.ratio}">
        ${media(item)}
        ${group.length > 1 && best(group) === i ? `<span class="badge">${icon('star')}Лучший в серии · ${group.length}</span>` : ''}
        <button class="expand" data-action="view:${i}" aria-label="Увеличить">${icon('expand')}</button>
      </div>
      <div class="sticker discard">${icon('trash')}</div><div class="sticker keep">${icon('check')}</div>
    </div>
    ${
      suggest
        ? recommendation()
        : `<div class="row details"><span class="truncate">${text(item.name)} · ${mb(item.size)}</span>
    ${canPair ? btn('pair', 'Сравнить пару', 'link', 'cards') : group.length > 1 ? btn('compare', `Посмотреть серию · ${group.length}`, 'link', 'cards') : '<span aria-hidden="true" style="height:44px"></span>'}</div>`
    }
    <div class="controls">
      ${control('trash', 'В корзину', 'negative', 'trash')}
      ${control('undo', 'Назад', 'undo', 'undo', engine.kad_can_undo() ? '' : 'disabled')}
      ${control('keep', 'Оставить', 'positive', 'check')}
    </div></section>`;
}
function trash() {
  const list = bin();
  if (!list.length)
    return empty(
      'trash',
      'Корзина пуста',
      'Здесь появятся кадры, которые вы смахнули влево.',
      btn('home', 'К разбору'),
    );
  return `<section class="panel"><div class="row"><h2>${demo ? 'Пример · ' : ''}Корзина</h2><b>${list.length} шт.</b></div>
    <p class="note">${demo ? 'В примере используются тестовые снимки.' : 'Safari не может удалить оригиналы. Сверьте кадры, удалите их в «Фото» и подтвердите результат здесь. Для прямого удаления используйте версию для iPhone.'}</p>
    <div class="items">${list
      .map(
        (item) => `<div class="item">
      ${item.thumb || item.url ? `<button data-action="view:${item.i}" aria-label="Просмотреть ${text(item.name)}">${item.thumb ? `<img alt="" src="${item.thumb}">` : `<span class="video">${icon('play')}</span>`}</button>` : `<span class="video">${icon('play')}</span>`}
      <span class="truncate">${text(item.name)}<small>${item.video ? 'Видео' : 'Фото'} · ${mb(item.size)}</small></span>
      ${btn('restore:' + item.i, 'Вернуть', 'link')}</div>`,
      )
      .join('')}</div>
      ${!demo ? btn('copy', 'Скопировать имена файлов', 'link', 'copy') : ''}
      ${btn('confirm', demo ? 'Очистить пример' : 'Подтвердить удаление', 'primary danger')}
      ${btn('home', 'К разбору', 'link')}
    </section>`;
}
function stats() {
  return `<section class="panel"><h2>Статистика</h2>
    <div class="summary">${icon('chart')}Удалено за всё время<strong>${totals.deleted.toLocaleString('ru')}</strong>фото и видео</div>
    <div class="metrics">
      <div class="row">Фотографии<b>${totals.deleted - totals.videos}</b></div>
      <div class="row">Видео<b>${totals.videos}</b></div>
      <div class="row">Объём файлов<b>${mb(totals.bytes)}</b></div>
      <div class="row">В корзине<b>${totals.pending.length}</b></div>
    </div><p class="note">Здесь учитываются только подтверждённые вами удаления в этом браузере. История хранится на устройстве и пропадёт при очистке данных сайта.</p>
    ${btn('home', 'К разбору')}</section>`;
}
function render(next = tab) {
  tab = next === 'review' && !items.length ? 'home' : next;
  for (const el of document.querySelectorAll('nav button')) {
    if (el.dataset.action === (tab === 'review' ? 'home' : tab)) el.setAttribute('aria-current', 'page');
    else el.removeAttribute('aria-current');
  }
  const n = loading ? 0 : bin().length;
  $('#count').hidden = !n;
  $('#count').textContent = n;
  if (tab === 'home') home();
  else main.innerHTML = tab === 'review' ? review() : tab === 'bin' ? trash() : stats();
  if ($('.preview')) bindSwipe($('.preview'));
  window.scrollTo(0, 0);
}
function reason(chosen, group) {
  const second = group
    .filter((i) => i !== chosen)
    .sort((a, b) => engine.kad_score(b) - engine.kad_score(a))[0];
  const sharp = engine.kad_focus(chosen) - engine.kad_focus(second) >= 4;
  const lit = engine.kad_light(chosen) - engine.kad_light(second) >= 4;
  if (sharp && lit) return 'Кадр резче, свет ровнее.';
  if (sharp) return 'На этом кадре лучше видны детали.';
  if (lit) return 'На этом кадре лучше освещение.';
  return 'Резкость и свет почти одинаковы.';
}
function compare(selected) {
  const group = pair || series();
  const recommended = pair
    ? engine.kad_score(pair[1]) > engine.kad_score(pair[0])
      ? pair[1]
      : pair[0]
    : best(group);
  selection = selected ?? recommended;
  const options = group
    .map(
      (i) => `<button aria-pressed="${selection === i}" data-action="select:${i}"
      style="--ratio:${items[i].ratio}">
    <img src="${pair ? items[i].url : items[i].thumb}" alt="${text(items[i].name)}">${i === recommended ? icon('star') : ''}</button>`,
    )
    .join('');
  modal(
    pair ? dayLabel(day) : `Серия · ${group.length}`,
    (pair ? '' : media(items[selection], 'large compare')) +
      `<div class="strip${pair ? ' pair' : ''}">${options}</div>
    <p class="note"><b>${selection === recommended ? reason(recommended, group) : 'Вы выбрали другой кадр.'}</b>
    ${pair ? 'Если оставить один кадр, второй попадёт в корзину.' : 'Остальные кадры серии попадут в корзину.'}</p>` +
      btn('choose', 'Оставить выбранный') +
      (pair ? btn('both', 'Оставить оба', 'link') : btn('cancel', 'Разобрать по одному', 'link')),
  );
  sheet.querySelector('[aria-pressed=true]').scrollIntoView({ block: 'nearest', inline: 'nearest' });
}
function apply() {
  if (!demo) {
    if (items.length && !day && engine.kad_cycle_kept()) {
      previousOrder = order;
      pass++;
      order = shuffle(indices().filter((i) => state(i) === 0));
      if (order[0] === current) {
        const j = 1 + Math.floor(Math.random() * (order.length - 1));
        [order[0], order[j]] = [order[j], order[0]];
      }
    }
    if (items.length)
      totals.pending = bin().map(({ name, size, video, thumb, i }) => ({ name, size, video, thumb, i }));
    writeHistory(totals, 'Память браузера недоступна. Эти изменения сохранятся только до перезагрузки.');
  }
  render();
}

function decide(keep) {
  const el = $('.preview');
  if (!el || moving) return;
  moving = true;
  const i = current;
  el.dataset.choice = keep ? 'keep' : 'bin';
  const end = () => {
    engine.kad_mark(i, keep ? 1 : 2);
    moving = false;
    apply();
  };
  if (matchMedia('(prefers-reduced-motion: reduce)').matches) return end();
  el.animate(
    [
      { transform: el.style.transform || 'none' },
      { transform: `translateX(${keep ? 120 : -120}%) rotate(${keep ? 16 : -16}deg)`, opacity: 0 },
    ],
    { duration: 170, fill: 'forwards' },
  ).finished.then(end, end);
}
function bindSwipe(el) {
  let drag;
  el.onpointerdown = (e) => {
    if (moving || e.button !== 0 || !e.isPrimary || e.target.closest('button')) return;
    if (e.target.tagName === 'VIDEO' && e.clientY > e.target.getBoundingClientRect().bottom - 58) return;
    drag = e.clientX;
    el.setPointerCapture(e.pointerId);
  };
  el.onpointermove = (e) => {
    if (drag == null || !e.isPrimary) return;
    const dx = e.clientX - drag;
    el.style.transform = `translateX(${dx}px) rotate(${dx / 17}deg)`;
    el.dataset.choice = Math.abs(dx) < 25 ? '' : dx > 0 ? 'keep' : 'bin';
  };
  el.onpointerup = (e) => {
    if (drag == null || !e.isPrimary) return;
    const dx = e.clientX - drag;
    drag = null;
    if (Math.abs(dx) > Math.min(80, el.clientWidth * 0.19)) decide(dx > 0);
    else reset();
  };
  function reset() {
    drag = null;
    el.dataset.choice = '';
    el.style.transform = '';
  }
  el.onpointercancel = reset;
}
function help() {
  modal(
    'Как пользоваться',
    `<p><b>Выберите фото и видео.</b> В браузере доступны только выбранные файлы, до 200 за раз. Каждый круг показывает их без повторов. Если осталось хотя бы два кадра, они автоматически перемешаются для нового круга. Кадры из корзины в него не попадут.</p>
  <p>Нажмите «Разбор» или логотип, чтобы вернуться на главную и продолжить позже. После перезагрузки сохраняются только список корзины, миниатюры и статистика.</p>
  <p><b>Смахивайте влево</b>, чтобы отправить кадр в корзину, <b>вправо</b> — чтобы оставить. Также работают кнопки и стрелки клавиатуры.</p>
  <p><b>Нажмите «Посмотреть серию»</b> под кадром, чтобы сравнить похожие снимки. Звезда отмечает рекомендацию по резкости и свету.</p>
  <p><b>Случайный день.</b> Переключайтесь между датами из выбранных файлов. Сначала появятся серии. Сравнить можно и два разных снимка за день.</p>
  <p><b>В Safari</b> оригиналы нужно удалить вручную в «Фото». В версии для iPhone удаление доступно прямо из корзины.</p>
  <p><b>На экран «Домой».</b> В Safari откройте «Поделиться» и выберите «На экран Домой».</p>` +
      btn('cancel', 'Понятно'),
  );
}
document.addEventListener('click', async (e) => {
  const action = e.target.closest('[data-action]')?.dataset.action;
  if (action === 'home') {
    if (loading) cancelled = true;
    return render('home');
  }
  if (!action || moving || (loading && action !== 'stop')) return;
  const [cmd, arg] = action.split(':');
  const i = Number(arg);
  if (sheet.open && cmd !== 'select') sheet.close();
  switch (cmd) {
    case 'bin':
    case 'stats':
      return render(cmd);
    case 'resume':
      return render('review');
    case 'help':
      return help();
    case 'stop':
      cancelled = true;
      return;
    case 'demo':
      return start();
    case 'random':
      return modal(
        'Случайный день',
        `<p>Выберите до 200 фото и видео. Мы случайно выберем день только среди этих файлов и покажем лучший кадр каждой серии.</p>
        <p>Для JPEG используем дату съёмки, если она доступна. В остальных случаях берём дату изменения файла. Она может отличаться от даты съёмки.</p>` +
          btn('pick-day', 'Выбрать фото и видео', 'primary', 'photo') +
          btn('demo-day', 'Попробовать на примере', 'link', 'play'),
      );
    case 'demo-day':
      return start(null, true);
    case 'shuffle':
      day = random(remainingDays().filter((d) => d !== day)) ?? day;
      return render();
    case 'pick-day':
    case 'pick':
      picker.dataset.mode = cmd;
      return picker.click();
    case 'exit':
      if (!demo && marked().length) return render('bin');
      return modal(
        'Завершить разбор?',
        `<p>${demo ? 'Все решения в примере будут сброшены.' : 'Оригиналы останутся в «Фото». Текущий отбор будет сброшен.'}</p>` +
          btn('finish', 'Завершить') +
          btn('cancel', 'Продолжить разбор', 'link'),
      );
    case 'finish':
      return finish();
    case 'trash':
      return decide(false);
    case 'keep':
      return decide(true);
    case 'undo': {
      const before = indices().map(state);
      engine.kad_undo();
      if (previousOrder && !engine.kad_can_undo()) {
        order = previousOrder;
        previousOrder = null;
        pass--;
      }
      const restored = before.findIndex((previous, j) => previous !== 0 && state(j) === 0);
      if (day && restored !== -1) day = items[restored].day;
      return apply();
    }
    case 'accept':
      engine.kad_choose(current);
      return apply();
    case 'pair':
      pair = [current, random(partners())];
      return compare();
    case 'compare':
      pair = null;
      return compare();
    case 'select':
      return compare(i);
    case 'both':
    case 'choose':
      if (pair) engine.kad_pair(pair[0], pair[1], cmd === 'both' ? 3 : selection === pair[0] ? 1 : 2);
      else engine.kad_choose(selection);
      return apply();
    case 'view': {
      const item = items[i] || bin().find((entry) => entry.i === i);
      return modal(
        item.url ? 'Просмотр' : 'Миниатюра',
        media(item, 'large') + `<p class="note">${text(item.name)}</p>`,
      );
    }
    case 'restore':
      if (items.length) engine.kad_mark(i, 1);
      else totals.pending = totals.pending.filter((entry) => entry.i !== i);
      return apply();
    case 'copy': {
      const names = bin()
        .map((item) => item.name)
        .join('\n');
      try {
        await navigator.clipboard.writeText(names);
        toast('Имена скопированы');
      } catch {
        modal('Имена файлов', `<pre>${text(names)}</pre>`);
      }
      return;
    }
    case 'confirm':
      if (demo) {
        engine.kad_commit();
        return render('review');
      }
      return modal(
        'Удалили в «Фото»?',
        `<p>В корзине ${bin().length} шт. Подтвердите, только если уже удалили все эти оригиналы вручную. Мы обновим статистику и очистим список.</p>` +
          btn('deleted', 'Да, уже удалено') +
          btn('cancel', 'Вернуться к списку', 'link'),
      );
    case 'deleted': {
      const list = bin();
      const next = {
        deleted: totals.deleted + list.length,
        videos: totals.videos + list.filter((x) => x.video).length,
        bytes: totals.bytes + list.reduce((sum, x) => sum + x.size, 0),
        pending: [],
      };
      // Keep the basket intact until the confirmation has been saved successfully.
      if (
        !writeHistory(next, 'Не удалось сохранить статистику. Корзина не очищена. Повторите подтверждение.')
      )
        return;
      totals = next;
      engine?.kad_commit();
      previousOrder = null;
      render(items.length ? 'review' : 'stats');
      toast('Статистика обновлена');
    }
  }
});
picker.onchange = () => {
  const batch = [...picker.files];
  picker.value = '';
  if (batch.length) start(batch, picker.dataset.mode === 'pick-day');
};
sheet.onclose = () => {
  if (!sheet.open) sheet.replaceChildren();
};
document.onkeydown = (e) => {
  if (e.repeat || sheet.open || e.target.tagName === 'VIDEO' || !$('.preview')) return;
  if (['ArrowLeft', 'ArrowRight'].includes(e.key)) {
    e.preventDefault();
    decide(e.key === 'ArrowRight');
  }
};
render();
if ('serviceWorker' in navigator)
  navigator.serviceWorker.register('./sw.js').catch(() => toast('Офлайн-режим недоступен'));
