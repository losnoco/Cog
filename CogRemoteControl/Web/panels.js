// Info and Signal Path, as sheets over Now Playing: what the Mac's Info and
// Signal Inspectors show.

import { get } from './api.js';
import { h, replace, time } from './dom.js';
import { icon } from './icons.js';
import { locale, t } from './strings.js';

const rawTagsKey = 'cog.remote.rawTags';

export function createSheets({ onError }) {
	const heading = h('h2', { class: 'sheet-title' });
	const body = h('div', { class: 'sheet-body' });
	const dialog = h('dialog', { class: 'sheet glass' },
		h('header', { class: 'sheet-header' },
			heading,
			h('button', { class: 'round', type: 'button', 'aria-label': t.close, title: t.close, onclick: () => dialog.close() }, icon('close'))),
		body);
	// A click on the backdrop, outside the sheet's box, closes it.
	dialog.addEventListener('click', (event) => {
		if (event.target === dialog) dialog.close();
	});
	document.body.append(dialog);

	function open(title, content) {
		heading.textContent = title;
		replace(body, content);
		if (!dialog.open) dialog.showModal();
	}

	// Info.

	const number = new Intl.NumberFormat(locale, { maximumFractionDigits: 1 });
	const dateFormat = new Intl.DateTimeFormat(locale, { dateStyle: 'medium', timeStyle: 'short' });

	function value(key, info) {
		const raw = info[key];
		switch (key) {
		case 'length': return raw ? time(raw) : null;
		case 'sample_rate': return raw ? `${number.format(raw / 1000)} kHz` : null;
		case 'bitrate': return raw ? `${raw} kbps` : null;
		case 'cuesheet': return raw ? t.yes : null;
		case 'replaygain': return raw?.applied && raw.applied !== 'none' ? t.gain[raw.applied] ?? raw.applied : null;
		case 'last_played': return raw ? dateFormat.format(new Date(raw)) : null;
		case 'play_count': return raw ? String(raw) : null;
		default: return raw === undefined || raw === null || raw === '' ? null : String(raw);
		}
	}

	const tagKeys = ['title', 'artist', 'album_artist', 'album', 'composer', 'track', 'disc', 'date', 'genre', 'comment'];
	const fileKeys = ['length', 'filename', 'sample_rate', 'channels', 'bitrate', 'bits_per_sample', 'codec', 'encoding',
		'cuesheet', 'replaygain', 'play_count', 'last_played'];

	const rows = (pairs) => h('dl', { class: 'fields' },
		pairs.flatMap(([label, text]) => [h('dt', {}, label), h('dd', {}, text)]));

	async function showInfo(index) {
		const raw = localStorage.getItem(rawTagsKey) === '1';
		const path = index === undefined || index === null ? '/v1/now-playing/info' : `/v1/playlist/entries/${index}/info`;
		let info;
		try {
			info = await get(`${path}${raw ? '?raw_tags=true' : ''}`);
		} catch (error) {
			if (error.status === 409) open(t.info, h('p', { class: 'empty' }, t.notPlaying));
			else onError(error);
			return;
		}
		const toggle = h('label', { class: 'toggle' },
			h('input', {
				type: 'checkbox', checked: raw,
				onchange: (event) => {
					localStorage.setItem(rawTagsKey, event.target.checked ? '1' : '0');
					showInfo(index);
				},
			}),
			h('span', {}, t.rawTags));
		const sections = [toggle];
		if (raw) {
			const tags = Object.entries(info.tags ?? {}).sort(([a], [b]) => a.localeCompare(b, undefined, { numeric: true }));
			sections.push(tags.length
				? rows(tags.map(([name, values]) => [name, values.join(', ')]))
				: h('p', { class: 'empty' }, t.noTags));
		} else {
			sections.push(rows(tagKeys.map((key) => [t.fields[key], value(key, info)]).filter(([, text]) => text)));
		}
		sections.push(rows(fileKeys.map((key) => [t.fields[key], value(key, info)]).filter(([, text]) => text)));
		open(info.title || t.info, sections);
	}

	// Signal Path.

	const verdicts = { bit_perfect: t.bitPerfect, modified: t.modified, unknown: t.unknown };

	async function showSignal() {
		let signal;
		try {
			signal = await get('/v1/signal');
		} catch (error) {
			if (error.status === 409) open(t.signal, h('p', { class: 'empty' }, t.notPlaying));
			else onError(error);
			return;
		}
		open(t.signal, [
			h('p', { class: `verdict ${signal.verdict}` }, h('span', { class: 'dot' }), verdicts[signal.verdict] ?? signal.verdict),
			h('ol', { class: 'stages' }, signal.stages.map((stage) =>
				h('li', { class: `stage ${stage.state}` },
					h('span', { class: 'stage-name' }, stage.name),
					stage.detail ? h('span', { class: 'stage-detail' }, stage.detail) : null,
					stage.format ? h('span', { class: 'stage-format' }, stage.format) : null))),
		]);
	}

	return { showInfo, showSignal, close: () => dialog.open && dialog.close() };
}
