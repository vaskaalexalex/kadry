// Decode one original at a time. Never copy full-resolution files into storage.
const canvas = document.createElement('canvas');
canvas.width = canvas.height = 96;
const ctx = canvas.getContext('2d', { willReadFrequently: true, alpha: false });

export async function inspect(file, engine, day = 0) {
  const video = file.type.startsWith('video/') || /\.(mov|mp4|webm|m4v)$/i.test(file.name);
  const url = URL.createObjectURL(file);
  const media = document.createElement(video ? 'video' : 'img');
  try {
    await new Promise((resolve, reject) => {
      const timer = setTimeout(reject, 15000);
      media[video ? 'onloadedmetadata' : 'onload'] = () => {
        clearTimeout(timer);
        resolve();
      };
      media.onerror = () => {
        clearTimeout(timer);
        reject();
      };
      if (video) {
        media.preload = 'metadata';
        media.muted = true;
        media.playsInline = true;
      }
      media.src = url;
    });
    // Capture the browser's oriented display dimensions before releasing the decoder.
    const ratio = video ? media.videoWidth / media.videoHeight : media.naturalWidth / media.naturalHeight;
    let thumb = '';
    if (!video) {
      ctx.fillStyle = '#000';
      ctx.fillRect(0, 0, 96, 96);
      ctx.drawImage(media, 0, 0, 96, 96);
      const pixels = ctx.getImageData(0, 0, 96, 96).data;
      new Uint8Array(engine.memory.buffer, engine.kad_pixels(), pixels.length).set(pixels);
      const { naturalWidth: w, naturalHeight: h } = media;
      const length = Math.min(w, h);
      ctx.drawImage(media, (w - length) / 2, (h - length) / 2, length, length, 0, 0, 96, 96);
      thumb = canvas.toDataURL('image/jpeg', 0.68);
    }
    if (day) engine.kad_add_day(video ? 0 : 1, 0, 0, day);
    else engine.kad_add(video ? 0 : 1, 0, 0);
    return {
      name: file.name,
      size: file.size,
      url,
      thumb,
      video,
      ratio: Number.isFinite(ratio) && ratio > 0 ? ratio : 1,
    };
  } catch {
    URL.revokeObjectURL(url);
    return null;
  } finally {
    media.removeAttribute('src');
    if (video) media.load();
  }
}

export async function examples() {
  const files = [];
  for (const [i, name] of ['coast', 'surf', 'alps'].entries()) {
    const blob = await (await fetch('./assets/' + name + '.jpg')).blob();
    files.push(new File([blob], 'Кадр ' + (i + 1) + '.jpg', { type: 'image/jpeg' }));
  }
  // An extra take of the mountain scene for exercising series comparison.
  const source = new Image();
  source.src = URL.createObjectURL(files[2]);
  try {
    await source.decode();
    const copy = document.createElement('canvas');
    copy.width = 600;
    copy.height = 750;
    copy.getContext('2d').drawImage(source, -8, -8, 632, 790);
    const photo = await new Promise((resolve) => copy.toBlob(resolve, 'image/jpeg', 0.72));
    files.push(new File([photo], 'Кадр 4.jpg', { type: 'image/jpeg' }));
  } finally {
    URL.revokeObjectURL(source.src);
  }
  return files;
}
