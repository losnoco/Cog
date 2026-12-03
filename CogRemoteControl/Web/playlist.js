// The shown playlist: a picker for the others, search, and its entries,
// loaded a page at a time as the list scrolls. A row plays when tapped; its
// menu queues, rates and shows its info.

import { get, post, put } from './api.js';
import { h, replace, time } from './dom.js';
import { icon } from './icons.js';
import { t } from './strings.js';

const pageSize = 200;

export function createPlaylist({ onShowInfo, onError }) {
	let query = '';
	let nextOffset = 0;
	let loading = false;
	let generation = 0;
	let currentURL = null;
	let openMenu = null;

	const picker = h('select', { class: 'picker', 'aria-label': t.playlists });
	const search = h('input', { type: 'search', class: 'search', placeholder: t.search, 'aria-label': t.search, autocomplete: 'off' });
	const list = h('ol', { class: 'entries' });
	const empty = h('p', { class: 'empty', hidden: true });
	const sentinel = h('div', { class: 'sentinel' });

	const element = h('section', { class: 'playlist' },
		h('header', { class: 'playlist-header' },
			h('div', { class: 'picker-frame' }, picker, icon('chevron', 'icon chevron')),
			h('label', { class: 'search-frame' }, icon('search'), search)),
		h('div', { class: 'scroller' }, list, empty, sentinel));

	const run = (promise) => promise.catch(onError);

	picker.addEventListener('change', () => {
		run(post(`/v1/playlists/${encodeURIComponent(picker.value)}/show`).then(() => reload()));
	});

	let searchTimer = null;
	search.addEventListener('input', () => {
		clearTimeout(searchTimer);
		searchTimer = setTimeout(() => {
			query = search.value.trim();
			loadEntries(true);
		}, 250);
	});

	new IntersectionObserver((records) => {
		if (records.some((record) => record.isIntersecting)) loadEntries(false);
	}, { root: element.querySelector('.scroller'), rootMargin: '400px' }).observe(sentinel);

	document.addEventListener('pointerdown', (event) => {
		if (openMenu && !openMenu.contains(event.target)) closeMenu();
	});
	document.addEventListener('keydown', (event) => {
		if (event.key === 'Escape') closeMenu();
	});

	async function loadPlaylists() {
		const { playlists } = await get('/v1/playlists');
		replace(picker, playlists.map((playlist) =>
			h('option', { value: playlist.id, selected: playlist.shown }, playlist.name || t.playlist)));
	}

	async function loadEntries(reset) {
		if (reset) {
			generation++;
			nextOffset = 0;
			loading = false;
			list.replaceChildren();
			empty.hidden = true;
		}
		if (loading || nextOffset === null) return;
		loading = true;
		const request = generation;
		const parameters = new URLSearchParams({ offset: nextOffset, limit: pageSize });
		if (query) parameters.set('query', query);
		try {
			const page = await get(`/v1/playlist?${parameters}`);
			if (request !== generation) return;
			list.append(...page.entries.map(row));
			nextOffset = page.next_offset ?? null;
			if (page.total === 0) {
				empty.textContent = query ? t.noResults : t.noEntries;
				empty.hidden = false;
			}
		} catch (error) {
			if (request === generation) onError(error);
		} finally {
			if (request === generation) loading = false;
		}
	}

	function row(entry) {
		const queued = h('span', { class: 'queued', hidden: !entry.queued, title: t.queued }, icon('queue'));
		const more = h('button', { class: 'more', type: 'button', 'aria-label': t.more, title: t.more });
		more.append(icon('more'));
		const item = h('li', { class: 'entry' },
			h('button', { class: 'entry-main', type: 'button', onclick: () => run(post(`/v1/playlist/entries/${entry.index}/play`)) },
				h('span', { class: 'texts' },
					h('span', { class: 'entry-title' }, entry.title || entry.url || ''),
					h('span', { class: 'entry-subtitle' }, [entry.artist, entry.album].filter(Boolean).join(' — '))),
				queued,
				h('span', { class: 'length' }, entry.length ? time(entry.length) : '')),
			more);
		item.dataset.url = entry.url ?? '';
		item.classList.toggle('current', entry.current || (currentURL !== null && entry.url === currentURL));
		more.addEventListener('click', () => showMenu(item, entry, queued));
		return item;
	}

	function showMenu(item, entry, queuedMarker) {
		const wasOpen = openMenu?.parentElement === item;
		closeMenu();
		if (wasOpen) return;
		const stars = [1, 2, 3, 4, 5].map((n) =>
			h('button', {
				class: `star${n <= (entry.rating ?? 0) ? ' on' : ''}`, type: 'button', 'aria-label': t.stars(n),
				onclick: () => {
					const rating = entry.rating === n ? 0 : n;
					entry.rating = rating;
					closeMenu();
					run(put(`/v1/playlist/entries/${entry.index}/rating`, { rating }));
				},
			}, icon('star')));
		const menu = h('div', { class: 'menu glass', role: 'menu' },
			h('button', { type: 'button', role: 'menuitem', onclick: () => { closeMenu(); run(post(`/v1/playlist/entries/${entry.index}/play`)); } },
				icon('play'), t.play),
			h('button', {
				type: 'button', role: 'menuitem',
				onclick: () => {
					closeMenu();
					run(post(`/v1/playlist/entries/${entry.index}/queue`).then((result) => {
						entry.queued = result.queued;
						queuedMarker.hidden = !result.queued;
					}));
				},
			}, icon('queue'), entry.queued ? t.unqueue : t.queue),
			h('div', { class: 'menu-stars', role: 'group', 'aria-label': t.rating }, stars),
			h('button', { type: 'button', role: 'menuitem', onclick: () => { closeMenu(); onShowInfo(entry.index); } },
				icon('info'), t.info));
		item.append(menu);
		item.classList.add('menu-open');
		openMenu = menu;
	}

	function closeMenu() {
		if (!openMenu) return;
		openMenu.parentElement?.classList.remove('menu-open');
		openMenu.remove();
		openMenu = null;
	}

	function reload() {
		closeMenu();
		return Promise.all([loadPlaylists(), loadEntries(true)]).catch(onError);
	}

	return {
		element,
		reload,
		/** Marks the rows of the track playing. */
		setCurrent(url) {
			currentURL = url ?? null;
			for (const item of list.children) {
				item.classList.toggle('current', currentURL !== null && item.dataset.url === currentURL);
			}
		},
	};
}
