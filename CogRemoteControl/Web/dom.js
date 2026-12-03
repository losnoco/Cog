// A small element builder. Text goes in as text, never as markup: tags and
// titles come from files.

/**
 * h('button', { class: 'x', onclick, 'aria-label': '…' }, child, …):
 * strings become text nodes, nulls and false are skipped.
 */
export function h(tag, attributes = {}, ...children) {
	const element = document.createElement(tag);
	for (const [key, value] of Object.entries(attributes ?? {})) {
		if (value === undefined || value === null || value === false) continue;
		if (key.startsWith('on') && typeof value === 'function') element.addEventListener(key.slice(2), value);
		else if (key === 'class') element.className = value;
		else if (key in element && typeof value !== 'string') element[key] = value;
		else element.setAttribute(key, value === true ? '' : String(value));
	}
	append(element, children);
	return element;
}

function append(element, children) {
	for (const child of children.flat(Infinity)) {
		if (child === null || child === undefined || child === false) continue;
		element.append(child instanceof Node ? child : document.createTextNode(String(child)));
	}
}

/** Replaces an element's children. */
export function replace(element, ...children) {
	element.replaceChildren();
	append(element, children);
}

/** 3:07, or 1:02:03. */
export function time(seconds) {
	if (!Number.isFinite(seconds) || seconds < 0) return '–:––';
	const s = Math.floor(seconds);
	const hours = Math.floor(s / 3600);
	const minutes = Math.floor((s % 3600) / 60);
	const rest = String(s % 60).padStart(2, '0');
	return hours > 0 ? `${hours}:${String(minutes).padStart(2, '0')}:${rest}` : `${minutes}:${rest}`;
}
