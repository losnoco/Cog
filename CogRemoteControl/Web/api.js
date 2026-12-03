// Talking to Cog's HTTP API: requests with the stored token, the artwork as
// a blob URL, and the event stream read with fetch, since EventSource can't
// send the token.

const tokenKey = 'cog.remote.token';

export const token = {
	get: () => localStorage.getItem(tokenKey),
	set: (value) => localStorage.setItem(tokenKey, value),
	clear: () => localStorage.removeItem(tokenKey),
};

/** The API wants a token, or another one. */
export class Unauthorized extends Error {}

function headers(extra = {}) {
	const result = { ...extra };
	const value = token.get();
	if (value) result.Authorization = `Bearer ${value}`;
	return result;
}

/**
 * One request. Resolves to the JSON object, null for 204, or a Blob for
 * anything else; rejects with Unauthorized on 401 and an Error carrying the
 * API's message otherwise.
 */
export async function request(method, path, body) {
	const init = { method, headers: headers(), cache: 'no-store' };
	if (body !== undefined) {
		init.headers['Content-Type'] = 'application/json';
		init.body = JSON.stringify(body);
	}
	const response = await fetch(path, init);
	if (response.status === 401) throw new Unauthorized();
	if (response.status === 204) return null;
	const type = response.headers.get('Content-Type') ?? '';
	if (!response.ok) {
		const message = type.startsWith('application/json') ? (await response.json()).error : response.statusText;
		const error = new Error(message);
		error.status = response.status;
		throw error;
	}
	return type.startsWith('application/json') ? response.json() : response.blob();
}

export const get = (path) => request('GET', path);
export const post = (path, body) => request('POST', path, body);
export const put = (path, body) => request('PUT', path, body);
export const del = (path) => request('DELETE', path);

/**
 * Reads /v1/events until stopped, reconnecting after a dropped connection
 * (the first event of each, `snapshot`, brings everything up to date).
 * `onEvent(name, data)` gets each event; `onConnection(connected)` each
 * change; `onUnauthorized()` a refused token, after which it stops.
 * Returns a function that stops it.
 */
export function streamEvents({ onEvent, onConnection, onUnauthorized }) {
	let stopped = false;
	let controller;
	let delay = 500;

	async function run() {
		while (!stopped) {
			controller = new AbortController();
			try {
				const response = await fetch('/v1/events', { headers: headers(), signal: controller.signal, cache: 'no-store' });
				if (response.status === 401) {
					stopped = true;
					onUnauthorized();
					return;
				}
				if (!response.ok || !response.body) throw new Error(response.statusText);
				onConnection(true);
				delay = 500;
				await read(response.body, onEvent);
			} catch (error) {
				if (stopped || error.name === 'AbortError') return;
			}
			onConnection(false);
			await new Promise((resolve) => setTimeout(resolve, delay));
			delay = Math.min(delay * 2, 8000);
		}
	}

	run();
	return () => {
		stopped = true;
		controller?.abort();
	};
}

async function read(body, onEvent) {
	const reader = body.pipeThrough(new TextDecoderStream()).getReader();
	let buffer = '';
	for (;;) {
		const { value, done } = await reader.read();
		if (done) return;
		buffer += value;
		let end;
		while ((end = buffer.indexOf('\n\n')) >= 0) {
			const block = buffer.slice(0, end);
			buffer = buffer.slice(end + 2);
			let name = 'message';
			const data = [];
			for (const line of block.split('\n')) {
				if (line.startsWith('event:')) name = line.slice(6).trim();
				else if (line.startsWith('data:')) data.push(line.slice(5).trimStart());
			}
			if (data.length === 0) continue; // a keepalive comment
			try {
				onEvent(name, JSON.parse(data.join('\n')));
			} catch (error) {
				console.error('Bad event', name, error);
			}
		}
	}
}
