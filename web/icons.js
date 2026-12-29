const shapes = {
  calendar:
    '<rect x="3" y="5" width="18" height="16" rx="3"/><path d="M7.5 3v4M16.5 3v4M3 10h18M8 14h.3M12 14h.3M16 14h.3M8 17.5h.3M12 17.5h.3"/>',
  shuffle:
    '<path d="M3 6h2c6 0 7 12 13 12h3m-3-3 3 3-3 3M3 18h2c2.2 0 3.7-1.6 5-3.5m4-5C15.3 7.6 16.8 6 19 6h2m-3-3 3 3-3 3"/>',
  cards:
    '<path d="M5.5 18.5 3 18a1.8 1.8 0 0 1-1.3-2.2l3-12A2 2 0 0 1 7 2.4l6 1.5"/><rect x="8" y="5" width="13" height="16" rx="2.8" transform="rotate(7 14 13)"/>',
  trash:
    '<path d="M3 6h18M9 6V4a1.5 1.5 0 0 1 1.5-1.5h3A1.5 1.5 0 0 1 15 4v2M5 6l.9 13A2.1 2.1 0 0 0 8 21h8a2.1 2.1 0 0 0 2.1-2L19 6M10 10v7m4-7v7"/>',
  chart: '<path stroke-width="2.5" d="M5 20v-6m7 6V4m7 16V9"/>',
  help: '<circle cx="12" cy="12" r="9.5"/><path d="M9.3 9a2.75 2.75 0 1 1 4.1 2.5c-1 .6-1.4 1-1.4 2M12 16.8v.1"/>',
  photo:
    '<rect x="3" y="3" width="18" height="18" rx="4"/><circle cx="8.5" cy="8.5" r="1.45"/><path d="m3.7 18.4 4.8-4.8a1.7 1.7 0 0 1 2.3 0l1.5 1.5 3.9-4a1.7 1.7 0 0 1 2.3 0L21 13.6"/>',
  check: '<path stroke-width="3.3" d="m4.5 12.5 5 5 10-11"/>',
  play: '<circle cx="12" cy="12" r="9.5"/><path fill="currentColor" stroke="none" d="M10 7.8a.6.6 0 0 0-.8.6v7.2a.6.6 0 0 0 .9.6l6-3.7a.6.6 0 0 0 0-1Z"/>',
  shield:
    '<path d="M12 2c-2 1.7-5.8 3.3-8 3.5v5C4 16 7.8 20 12 22c4.2-2 8-6 8-11.5v-5c-2.2-.2-6-1.8-8-3.5Z"/><path d="m8.6 11.7 2.3 2.2 4.6-4.6"/>',
  undo: '<path d="M3 10h11a6 6 0 1 1 0 12h-2M9 4l-6 6 6 6" transform="translate(0 -1)"/>',
  close: '<path d="M6 6l12 12M6 18 18 6"/>',
  star: '<path fill="currentColor" d="m12 2 2.8 6.4 7 1-5.2 4.9 1.3 7-5.9-3.4-6 3.4 1.4-7-5.3-4.9 7-1Z"/>',
  expand: '<path d="M4 10V4h6m4 0h6v6M4 14v6h6m4 0h6v-6"/>',
  copy: '<rect x="8" y="8" width="13" height="13" rx="3"/><path d="M5 16a2 2 0 0 1-2-2V6a3 3 0 0 1 3-3h8a2 2 0 0 1 2 2"/>',
};
export const icon = (name) =>
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
  shapes[name] +
  '</svg>';
