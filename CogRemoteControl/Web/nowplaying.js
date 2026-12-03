// Now Playing: the art, the track, the seek bar, the transport, volume,
// shuffle, repeat and rating, as MobileCog's Now Playing lays them out.

import { get, post, put } from './api.js';
import { h, replace, time } from './dom.js';
import { icon } from './icons.js';
import { palette } from './palette.js';
import { t } from './strings.js';

const shuffleModes = ['off', 'albums', 'all'];
const repeatModes = ['none', 'one', 'album', 'all'];
const shuffleLabels = { off: t.shuffleOff, albums: t.shuffleAlbums, all: t.shuffleAll };
const repeatLabels = { none: t.repeatNone, one: t.repeatOne, album: t.repeatAlbum, all: t.repeatAll };

/** The things that make the current track another one. */
const identity = (track) =>
	track && track.status !== 'stopped' ? [track.url, track.title, track.artist, track.album, track.length].join('\u0000') : '';

/**
 * Builds the view. `onPalette(colors or null)` themes the page;
 * `onShowInfo()`, `onShowSignal()` and `onShowPlaylist()` open the others;
 * `onError(error)` reports a failed request.
 */
export function createNowPlaying({ onPalette, onShowInfo, onShowSignal, onShowPlaylist, onError }) {
	let track = { status: 'stopped' };
	let trackID = '';
	let position = { seconds: 0, at: performance.now() };
	let volume = 0;
	let shuffle = 'off';
	let repeat = 'none';
	let seeking = false;
	let volumeHeldUntil = 0;
	let artURL = null;
	let artRequest = 0;

	const art = h('img', { class: 'art', alt: '', hidden: true });
	const artPlaceholder = h('div', { class: 'art placeholder' }, icon('note'));
	const title = h('h1', { class: 'title' });
	const subtitle = h('p', { class: 'subtitle' });
	const seek = h('input', { type: 'range', class: 'slider seek', min: 0, max: 1, step: 0.1, value: 0, 'aria-label': t.position });
	const elapsed = h('span', { class: 'elapsed' });
	const remaining = h('span', { class: 'remaining' });
	const format = h('span', { class: 'format' });
	const playButton = h('button', { class: 'play glass', type: 'button' });
	const volumeSlider = h('input', { type: 'range', class: 'slider volume', min: 0, max: 100, step: 1, value: 0, 'aria-label': t.volume });
	const shuffleButton = h('button', { class: 'mode glass', type: 'button' }, icon('shuffle'));
	const repeatButton = h('button', { class: 'mode glass', type: 'button' }, icon('repeat'), h('span', { class: 'badge' }));
	const stars = [1, 2, 3, 4, 5].map((n) =>
		h('button', { class: 'star', type: 'button', 'aria-label': t.stars(n), onclick: () => rate(n) }, icon('star')));

	const run = (promise) => promise.catch(onError);

	const element = h('section', { class: 'now-playing' },
		h('div', { class: 'art-frame' }, art, artPlaceholder),
		h('div', { class: 'track' },
			h('div', { class: 'titles' }, title, subtitle),
			h('button', { class: 'round glass', type: 'button', 'aria-label': t.info, title: t.info, onclick: () => onShowInfo() }, icon('info'))),
		h('div', { class: 'progress' }, seek, h('div', { class: 'times' }, elapsed, format, remaining)),
		h('div', { class: 'transport' },
			h('button', { class: 'skip', type: 'button', 'aria-label': t.previous, title: t.previous, onclick: () => run(post('/v1/previous')) }, icon('previous')),
			playButton,
			h('button', { class: 'skip', type: 'button', 'aria-label': t.next, title: t.next, onclick: () => run(post('/v1/next')) }, icon('next'))),
		h('div', { class: 'volume-row' }, icon('volumeLow'), volumeSlider, icon('volumeHigh')),
		h('div', { class: 'modes' },
			shuffleButton,
			h('div', { class: 'stars', role: 'group', 'aria-label': t.rating }, stars),
			repeatButton),
		h('div', { class: 'extras' },
			h('button', { class: 'round glass', type: 'button', 'aria-label': t.signal, title: t.signal, onclick: () => onShowSignal() }, icon('waveform')),
			h('button', { class: 'round glass show-playlist', type: 'button', 'aria-label': t.playlist, title: t.playlist, onclick: () => onShowPlaylist() }, icon('list'))));

	// The transport.
	playButton.addEventListener('click', () => {
		// Pause toggles; play resumes a paused track or starts one.
		const playing = track.status === 'playing';
		if (track.status !== 'stopped') {
			position = { seconds: currentPosition(), at: performance.now() };
			track = { ...track, status: playing ? 'paused' : 'playing' };
			renderState();
		}
		run(post(playing ? '/v1/pause' : '/v1/play'));
	});
	shuffleButton.addEventListener('click', () => {
		shuffle = shuffleModes[(shuffleModes.indexOf(shuffle) + 1) % shuffleModes.length];
		renderModes();
		run(put('/v1/shuffle', { mode: shuffle }));
	});
	repeatButton.addEventListener('click', () => {
		repeat = repeatModes[(repeatModes.indexOf(repeat) + 1) % repeatModes.length];
		renderModes();
		run(put('/v1/repeat', { mode: repeat }));
	});

	// Seeking: the bar follows the finger, and playback jumps on release.
	seek.addEventListener('input', () => {
		seeking = true;
		renderTimes(Number(seek.value));
	});
	seek.addEventListener('change', () => {
		const seconds = Number(seek.value);
		position = { seconds, at: performance.now() };
		seeking = false;
		run(put('/v1/position', { position: seconds }));
	});

	// Volume: sent as it moves, a few times a second; echoes of older values
	// are ignored meanwhile.
	let volumeTimer = null;
	volumeSlider.addEventListener('input', () => {
		volume = Number(volumeSlider.value);
		volumeHeldUntil = performance.now() + 600;
		fill(volumeSlider, volume / 100);
		if (volumeTimer) return;
		volumeTimer = setTimeout(() => {
			volumeTimer = null;
			run(put('/v1/volume', { volume }));
		}, 120);
	});

	function rate(n) {
		const rating = track.rating === n ? 0 : n;
		track = { ...track, rating };
		renderRating();
		run(put('/v1/now-playing/rating', { rating }));
	}

	// Rendering.

	function fill(slider, fraction) {
		slider.style.setProperty('--fill', `${Math.max(0, Math.min(1, fraction)) * 100}%`);
	}

	function currentPosition() {
		if (track.status !== 'playing') return position.seconds;
		return position.seconds + (performance.now() - position.at) / 1000;
	}

	function renderTimes(seconds) {
		const length = track.length ?? 0;
		elapsed.textContent = track.status === 'stopped' ? '' : time(seconds);
		remaining.textContent = track.status === 'stopped' || !length ? '' : `−${time(Math.max(0, length - seconds))}`;
		if (!seeking) seek.value = String(seconds);
		fill(seek, length ? seconds / length : 0);
	}

	function renderTrack() {
		const stopped = track.status === 'stopped';
		title.textContent = stopped ? t.notPlaying : track.title || '';
		subtitle.textContent = stopped ? '' : [track.artist, track.album].filter(Boolean).join(' — ');
		seek.max = String(track.length || 1);
		seek.disabled = stopped || track.seekable === false;
		element.classList.toggle('stopped', stopped);
		renderState();
		renderRating();
		renderTimes(currentPosition());
	}

	function renderState() {
		const playing = track.status === 'playing';
		replace(playButton, icon(playing ? 'pause' : 'play'));
		playButton.setAttribute('aria-label', playing ? t.pause : t.play);
		playButton.title = playing ? t.pause : t.play;
		element.classList.toggle('paused', track.status === 'paused');
	}

	function renderRating() {
		const rating = track.rating ?? 0;
		stars.forEach((star, i) => {
			star.classList.toggle('on', i < rating);
			star.setAttribute('aria-pressed', String(i < rating));
			star.disabled = track.status === 'stopped';
		});
	}

	function renderModes() {
		shuffleButton.classList.toggle('on', shuffle !== 'off');
		shuffleButton.setAttribute('aria-label', shuffleLabels[shuffle]);
		shuffleButton.title = shuffleLabels[shuffle];
		repeatButton.classList.toggle('on', repeat !== 'none');
		repeatButton.querySelector('.badge').textContent = repeat === 'one' ? '1' : repeat === 'album' ? 'A' : '';
		repeatButton.setAttribute('aria-label', repeatLabels[repeat]);
		repeatButton.title = repeatLabels[repeat];
	}

	function renderVolume() {
		if (performance.now() < volumeHeldUntil) return;
		volumeSlider.value = String(volume);
		fill(volumeSlider, volume / 100);
	}

	// The art and its colors, loaded again for each track.
	async function loadArt() {
		const request = ++artRequest;
		let url = null;
		if (track.status !== 'stopped') {
			try {
				const blob = await get('/v1/now-playing/artwork');
				if (blob instanceof Blob) url = URL.createObjectURL(blob);
			} catch {
				// No art: the placeholder and the plain colors.
			}
		}
		if (request !== artRequest) {
			if (url) URL.revokeObjectURL(url);
			return;
		}
		if (artURL) URL.revokeObjectURL(artURL);
		artURL = url;
		if (!url) {
			art.hidden = true;
			art.removeAttribute('src');
			artPlaceholder.hidden = false;
			onPalette(null);
			return;
		}
		art.onload = () => {
			art.hidden = false;
			artPlaceholder.hidden = true;
			try {
				onPalette(palette(art));
			} catch {
				onPalette(null);
			}
		};
		art.onerror = () => {
			art.hidden = true;
			artPlaceholder.hidden = false;
			onPalette(null);
		};
		art.src = url;
	}

	async function loadFormat() {
		try {
			setFormat(await get('/v1/signal'));
		} catch {
			setFormat(null);
		}
	}

	function setFormat(signal) {
		format.textContent = signal?.summary ?? '';
	}

	function setTrack(next) {
		track = next ?? { status: 'stopped' };
		if (typeof track.position === 'number') position = { seconds: track.position, at: performance.now() };
		const id = identity(track);
		const changed = id !== trackID;
		trackID = id;
		renderTrack();
		if (changed) {
			loadArt();
			loadFormat();
		}
	}

	// Keeps the seek bar moving between the server's position events.
	function tick() {
		if (track.status === 'playing' && !seeking) renderTimes(currentPosition());
		requestAnimationFrame(tick);
	}
	requestAnimationFrame(tick);

	renderModes();
	renderTrack();

	return {
		element,
		/** The whole state: /v1/status, or the snapshot event. */
		apply(status) {
			volume = status.volume ?? volume;
			shuffle = status.shuffle ?? shuffle;
			repeat = status.repeat ?? repeat;
			renderVolume();
			renderModes();
			trackID = ''; // a snapshot may come after a reconnect: reload the art
			setTrack(status.now_playing);
		},
		event(name, data) {
			switch (name) {
			case 'track':
				setTrack(data);
				break;
			case 'state':
				if (data.status === 'stopped') {
					setTrack({ status: 'stopped' });
				} else {
					position = { seconds: currentPosition(), at: performance.now() };
					track = { ...track, status: data.status };
					renderState();
				}
				break;
			case 'position':
				if (!seeking) position = { seconds: data.position, at: performance.now() };
				break;
			case 'volume':
				volume = data.volume;
				renderVolume();
				break;
			case 'shuffle':
				shuffle = data.mode;
				renderModes();
				break;
			case 'repeat':
				repeat = data.mode;
				renderModes();
				break;
			case 'rating':
				track = { ...track, rating: data.rating };
				renderRating();
				break;
			case 'signal':
				setFormat(data.summary ? data : null);
				break;
			}
		},
		get track() {
			return track;
		},
	};
}
