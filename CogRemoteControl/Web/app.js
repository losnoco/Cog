// Cog's web remote: Now Playing beside (or over) the playlist, in the
// playing album's colors, kept live by the API's event stream.

import { get, streamEvents, token, Unauthorized } from './api.js';
import { h, replace } from './dom.js';
import { icon } from './icons.js';
import { createNowPlaying } from './nowplaying.js';
import { createPairing, takeTokenFromAddress } from './pairing.js';
import { createSheets } from './panels.js';
import { createPlaylist } from './playlist.js';
import { t } from './strings.js';

const root = document.getElementById('app');
const themeColor = document.querySelector('meta[name="theme-color"]');
document.title = t.title;

// The album's gradient, cross-faded between two layers as MobileCog's
// AlbumGradient animates between palettes.
const layers = [...document.querySelectorAll('.backdrop-layer')];
let shownLayer = 0;

function setPalette(colors) {
	const next = layers[1 - shownLayer];
	next.style.setProperty('--album-top', colors?.top ?? '');
	next.style.setProperty('--album-bottom', colors?.bottom ?? '');
	next.classList.add('shown');
	layers[shownLayer].classList.remove('shown');
	shownLayer = 1 - shownLayer;
	if (colors) document.documentElement.style.setProperty('--accent', colors.accent);
	else document.documentElement.style.removeProperty('--accent');
	themeColor.content = colors?.top ?? getComputedStyle(document.documentElement).getPropertyValue('--album-top').trim();
}

// Brief messages for requests that fail.
const toast = h('div', { class: 'toast glass', role: 'status', hidden: true });
let toastTimer = null;
function showToast(text) {
	toast.textContent = text;
	toast.hidden = false;
	clearTimeout(toastTimer);
	toastTimer = setTimeout(() => (toast.hidden = true), 3500);
}

let stopEvents = null;

function pair(message) {
	stopEvents?.();
	stopEvents = null;
	setPalette(null);
	replace(root, createPairing({ message, onToken: start }));
}

function onError(error) {
	if (error instanceof Unauthorized) pair(t.wrongToken);
	else showToast(error.message || t.unreachable);
}

async function start() {
	let status;
	try {
		status = await get('/v1/status');
	} catch (error) {
		if (error instanceof Unauthorized) pair(token.get() ? t.wrongToken : null);
		else pair(t.unreachable);
		return;
	}

	const sheets = createSheets({ onError });
	const playlist = createPlaylist({ onShowInfo: (index) => sheets.showInfo(index), onError });
	const nowPlaying = createNowPlaying({
		onPalette: setPalette,
		onShowInfo: () => sheets.showInfo(null),
		onShowSignal: () => sheets.showSignal(),
		onShowPlaylist: () => root.classList.toggle('playlist-open'),
		onError,
	});
	const banner = h('div', { class: 'banner glass', hidden: true }, t.reconnecting);
	const closePlaylist = h('button', {
		class: 'round glass close-playlist', type: 'button', 'aria-label': t.close, title: t.close,
		onclick: () => root.classList.remove('playlist-open'),
	}, icon('close'));
	playlist.element.prepend(closePlaylist);

	replace(root, playlist.element, nowPlaying.element, banner, toast);
	root.classList.add('remote');

	nowPlaying.apply(status);
	playlist.setCurrent(status.now_playing?.url);
	playlist.reload();

	let shownPlaylist = status.shown_playlist;
	stopEvents = streamEvents({
		onEvent(name, data) {
			switch (name) {
			case 'snapshot':
				nowPlaying.apply(data);
				playlist.setCurrent(data.now_playing?.url);
				if (data.shown_playlist !== shownPlaylist) {
					shownPlaylist = data.shown_playlist;
					playlist.reload();
				}
				break;
			case 'track':
				nowPlaying.event(name, data);
				playlist.setCurrent(data.status === 'stopped' ? null : data.url);
				break;
			case 'playlist':
				if (data.shown_playlist !== shownPlaylist) {
					shownPlaylist = data.shown_playlist;
					playlist.reload();
				}
				break;
			default:
				nowPlaying.event(name, data);
			}
		},
		onConnection(connected) {
			banner.hidden = connected;
		},
		onUnauthorized() {
			pair(t.wrongToken);
		},
	});
}

// Mobile Safari zooms on a pinch whatever the viewport says, outside a home
// screen web app; its gesture events are the way to stop it.
for (const type of ['gesturestart', 'gesturechange', 'gestureend']) {
	document.addEventListener(type, (event) => event.preventDefault(), { passive: false });
}

takeTokenFromAddress();
start();
