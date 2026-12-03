// The album's colors, worked out as MobileCog's ArtworkPalette does
// (iOS/App/ArtworkView.swift): a dark gradient from the art's own colors,
// behind light text, and its most vivid color, made bright enough to read
// on that.

function toHSB(r, g, b) {
	const max = Math.max(r, g, b);
	const min = Math.min(r, g, b);
	const delta = max - min;
	let hue = 0;
	if (delta > 0) {
		if (max === r) hue = ((g - b) / delta) % 6;
		else if (max === g) hue = (b - r) / delta + 2;
		else hue = (r - g) / delta + 4;
		hue /= 6;
		if (hue < 0) hue += 1;
	}
	return { hue, saturation: max === 0 ? 0 : delta / max, brightness: max };
}

function css({ hue, saturation, brightness }) {
	const f = (n) => {
		const k = (n + hue * 6) % 6;
		return brightness - brightness * saturation * Math.max(0, Math.min(k, 4 - k, 1));
	};
	const channel = (value) => Math.round(value * 255);
	return `rgb(${channel(f(5))} ${channel(f(3))} ${channel(f(1))})`;
}

/** An average, kept dark under light text. */
function background({ r, g, b, n }) {
	const count = Math.max(n, 1);
	const color = toHSB(r / count, g / count, b / count);
	return css({
		hue: color.hue,
		saturation: Math.min(color.saturation, 0.7),
		brightness: Math.min(color.brightness, 0.38) * 0.85 + 0.06,
	});
}

/**
 * `{ top, bottom, accent }` as CSS colors, from a loaded image (same-origin
 * or a blob URL), read from a thumbnail a few dozen pixels across.
 */
export function palette(image) {
	const scale = 40 / Math.max(image.naturalWidth, image.naturalHeight, 1);
	const width = Math.max(1, Math.round(image.naturalWidth * scale));
	const height = Math.max(1, Math.round(image.naturalHeight * scale));
	const canvas = document.createElement('canvas');
	canvas.width = width;
	canvas.height = height;
	const context = canvas.getContext('2d', { willReadFrequently: true });
	context.drawImage(image, 0, 0, width, height);
	const pixels = context.getImageData(0, 0, width, height).data;

	const halves = [{ r: 0, g: 0, b: 0, n: 0 }, { r: 0, g: 0, b: 0, n: 0 }];
	// Vivid pixels by hue, in twelve slices: each slice's weight, and its
	// colors summed.
	const slices = Array.from({ length: 12 }, () => ({ weight: 0, r: 0, g: 0, b: 0 }));
	for (let y = 0; y < height; y++) {
		for (let x = 0; x < width; x++) {
			const i = (y * width + x) * 4;
			const r = pixels[i] / 255, g = pixels[i + 1] / 255, b = pixels[i + 2] / 255;
			const half = halves[y < Math.floor(height / 2) ? 0 : 1];
			half.r += r; half.g += g; half.b += b; half.n += 1;

			const { hue, saturation, brightness } = toHSB(r, g, b);
			if (saturation <= 0.3 || brightness <= 0.25) continue;
			const slice = slices[Math.min(Math.floor(hue * 12), 11)];
			const weight = saturation * brightness;
			slice.weight += weight;
			slice.r += r * weight; slice.g += g * weight; slice.b += b * weight;
		}
	}

	let accent = 'rgb(235 235 235)';
	const vivid = slices.reduce((best, slice) => (slice.weight > best.weight ? slice : best));
	if (vivid.weight > width * height * 0.02) {
		const color = toHSB(vivid.r / vivid.weight, vivid.g / vivid.weight, vivid.b / vivid.weight);
		accent = css({
			hue: color.hue,
			saturation: Math.min(Math.max(color.saturation, 0.45), 0.85),
			brightness: Math.max(color.brightness, 0.9),
		});
	}
	return { top: background(halves[0]), bottom: background(halves[1]), accent };
}
