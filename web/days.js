// Treat EXIF's wall date as the local date at capture. Avoid UTC conversion near midnight.
function dayKey(year, month, day) {
  const d = new Date(year, month - 1, day, 12);
  return year >= 1000 &&
    year <= 9999 &&
    d.getFullYear() === year &&
    d.getMonth() === month - 1 &&
    d.getDate() === day
    ? year * 10000 + month * 100 + day
    : 0;
}

export function dayLabel(key) {
  if (key === 1) return 'Без даты';
  return new Date(
    Math.floor(key / 10000),
    (Math.floor(key / 100) % 100) - 1,
    key % 100,
    12,
  ).toLocaleDateString('ru', { day: 'numeric', month: 'long', year: 'numeric' });
}

// Offsets below are relative to the TIFF header and constrained to one APP1 segment.
function exifDay(tiff) {
  const order = tiff.getUint16(0);
  if (order !== 0x4949 && order !== 0x4d4d) return 0;
  const u16 = (p) => tiff.getUint16(p, order === 0x4949);
  const u32 = (p) => tiff.getUint32(p, order === 0x4949);
  if (u16(2) !== 42) return 0;
  function pointer(dir, tag, type, count) {
    if (dir < 8) return 0;
    const end = dir + 2 + u16(dir) * 12;
    if (end > tiff.byteLength) return 0;
    for (let p = dir + 2; p < end; p += 12) {
      if (u16(p) === tag && u16(p + 2) === type && u32(p + 4) === count) return u32(p + 8);
    }
    return 0;
  }
  const exif = pointer(u32(4), 0x8769, 4, 1);
  const original = pointer(exif, 0x9003, 2, 20);
  if (!original || original + 20 > tiff.byteLength) return 0;
  const date = String.fromCharCode(...new Uint8Array(tiff.buffer, tiff.byteOffset + original, 10));
  if (!/^\d{4}:\d{2}:\d{2}$/.test(date)) return 0;
  return dayKey(...date.split(':').map(Number));
}

function jpegDay(buffer) {
  const view = new DataView(buffer);
  if (view.getUint16(0) !== 0xffd8) return 0;
  let p = 2;
  while (p + 4 <= view.byteLength && view.getUint8(p) === 0xff) {
    const marker = view.getUint8(p + 1);
    if (marker === 0xda || marker === 0xd9) break;
    if (marker === 0xff) {
      p++;
      continue;
    }
    const size = view.getUint16(p + 2);
    if (size < 2 || p + size + 2 > view.byteLength) break;
    if (
      marker === 0xe1 &&
      size >= 16 &&
      view.getUint32(p + 4) === 0x45786966 &&
      view.getUint16(p + 8) === 0
    ) {
      return exifDay(new DataView(buffer, p + 10, size - 8));
    }
    p += size + 2;
  }
  return 0;
}

export async function fileDay(file) {
  if (file.type === 'image/jpeg' || /\.jpe?g$/i.test(file.name)) {
    try {
      const day = jpegDay(await file.slice(0, 256 * 1024).arrayBuffer());
      if (day) return { day, source: 'Дата съёмки' };
    } catch {
      // A damaged or truncated header should not prevent reviewing the image.
    }
  }
  const d = new Date(file.lastModified);
  const day = dayKey(d.getFullYear(), d.getMonth() + 1, d.getDate());
  return { day: day || 1, source: day ? 'Дата изменения файла' : 'Дата недоступна' };
}
