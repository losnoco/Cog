// The web remote's icons: drawn for it, 24 by 24, in currentColor. Trusted
// markup, the only HTML the remote inserts as such.

const svg = (body, { fill = true } = {}) =>
	`<svg viewBox="0 0 24 24" aria-hidden="true" ${fill ? 'fill="currentColor"' : 'fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"'}>${body}</svg>`;

export const icons = {
	play: svg('<path d="M8 5.5v13a1 1 0 0 0 1.5.86l11-6.5a1 1 0 0 0 0-1.72l-11-6.5A1 1 0 0 0 8 5.5Z"/>'),
	pause: svg('<rect x="6" y="5" width="4.5" height="14" rx="1.2"/><rect x="13.5" y="5" width="4.5" height="14" rx="1.2"/>'),
	next: svg('<path d="M3.5 6.2v11.6a.9.9 0 0 0 1.4.75L12 13.6v4.2a.9.9 0 0 0 1.4.75l8.3-5.8a.9.9 0 0 0 0-1.5l-8.3-5.8A.9.9 0 0 0 12 6.2v4.2L4.9 5.45a.9.9 0 0 0-1.4.75Z"/>'),
	previous: svg('<path d="M20.5 6.2v11.6a.9.9 0 0 1-1.4.75L12 13.6v4.2a.9.9 0 0 1-1.4.75l-8.3-5.8a.9.9 0 0 1 0-1.5l8.3-5.8A.9.9 0 0 1 12 6.2v4.2l7.1-4.95a.9.9 0 0 1 1.4.75Z"/>'),
	shuffle: svg('<path d="M3 7h3.5c2 0 3 1 4.2 2.6l2.6 4.8C14.5 16 15.5 17 17.5 17H21"/><path d="M18 14l3 3-3 3"/><path d="M3 17h3.5c1.4 0 2.3-.5 3.1-1.4"/><path d="M14.4 8.4C15.2 7.5 16.1 7 17.5 7H21"/><path d="M18 4l3 3-3 3"/>', { fill: false }),
	repeat: svg('<path d="M4 11V9.5A2.5 2.5 0 0 1 6.5 7H20"/><path d="M17 4l3 3-3 3"/><path d="M20 13v1.5a2.5 2.5 0 0 1-2.5 2.5H4"/><path d="M7 20l-3-3 3-3"/>', { fill: false }),
	star: svg('<path d="M12 3.2l2.6 5.5 6 .7-4.4 4.1 1.2 6-5.4-3-5.4 3 1.2-6-4.4-4.1 6-.7Z"/>'),
	starOutline: svg('<path d="M12 3.2l2.6 5.5 6 .7-4.4 4.1 1.2 6-5.4-3-5.4 3 1.2-6-4.4-4.1 6-.7Z"/>', { fill: false }),
	list: svg('<path d="M9 6h11M9 12h11M9 18h11"/><circle cx="4.5" cy="6" r=".6"/><circle cx="4.5" cy="12" r=".6"/><circle cx="4.5" cy="18" r=".6"/>', { fill: false }),
	info: svg('<circle cx="12" cy="12" r="9"/><path d="M12 11v5.5"/><path d="M12 7.6v.1"/>', { fill: false }),
	waveform: svg('<path d="M3 12h1.5M7 8v8M10.5 4.5v15M14 8v8M17.5 10v4M21 12h-1"/>', { fill: false }),
	search: svg('<circle cx="11" cy="11" r="6.5"/><path d="M20 20l-4.4-4.4"/>', { fill: false }),
	volumeLow: svg('<path d="M4 9.5h3l4.5-4v13L7 14.5H4Z" fill="currentColor" stroke="none"/><path d="M15 9.5a3.5 3.5 0 0 1 0 5"/>', { fill: false }),
	volumeHigh: svg('<path d="M4 9.5h3l4.5-4v13L7 14.5H4Z" fill="currentColor" stroke="none"/><path d="M15 9.5a3.5 3.5 0 0 1 0 5"/><path d="M17.8 6.8a7.3 7.3 0 0 1 0 10.4"/>', { fill: false }),
	more: svg('<circle cx="5.5" cy="12" r="1.7"/><circle cx="12" cy="12" r="1.7"/><circle cx="18.5" cy="12" r="1.7"/>'),
	close: svg('<path d="M6 6l12 12M18 6L6 18"/>', { fill: false }),
	queue: svg('<path d="M4 6h11M4 12h11M4 18h7"/><path d="M18 14v7M14.5 17.5h7"/>', { fill: false }),
	note: svg('<path d="M9 17.5V6.2l10-2.2v11.3"/><circle cx="6.5" cy="17.5" r="2.5"/><circle cx="16.5" cy="15.3" r="2.5"/>', { fill: false }),
	chevron: svg('<path d="M7 10l5 5 5-5"/>', { fill: false }),
};

/** An element holding an icon. */
export function icon(name, className = 'icon') {
	const span = document.createElement('span');
	span.className = className;
	span.innerHTML = icons[name];
	return span;
}
