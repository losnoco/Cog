// Pairing: a token from the pairing link (#token=…, which never reaches the
// server or its logs), or typed in.

import { token } from './api.js';
import { h } from './dom.js';
import { t } from './strings.js';

/** Stores a token handed over in the address, and takes it out of it. */
export function takeTokenFromAddress() {
	const parameters = new URLSearchParams(location.hash.slice(1));
	const value = parameters.get('token');
	if (!value) return;
	token.set(value);
	history.replaceState(null, '', location.pathname + location.search);
}

/**
 * The pairing view. `message` says why it shows; `onToken()` is called once
 * a token has been stored.
 */
export function createPairing({ message, onToken }) {
	const input = h('input', {
		type: 'password', class: 'token-field', autocomplete: 'off', autocapitalize: 'off',
		spellcheck: false, 'aria-label': t.token, placeholder: t.token,
	});
	const form = h('form', {
		class: 'pairing glass',
		onsubmit: (event) => {
			event.preventDefault();
			const value = input.value.trim();
			if (!value) return;
			token.set(value);
			onToken();
		},
	},
	h('h1', {}, t.pairTitle),
	h('p', {}, t.pairText),
	message ? h('p', { class: 'pairing-error', role: 'alert' }, message) : null,
	input,
	h('button', { type: 'submit', class: 'primary' }, t.connect));
	queueMicrotask(() => input.focus());
	return form;
}
