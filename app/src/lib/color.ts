/** Dominant-ish color of an image (average of the more saturated pixels), darkened for backgrounds. */
export async function dominantColor(src: string): Promise<string> {
	const img = new Image();
	img.src = src;
	await img.decode();
	const c = document.createElement('canvas');
	c.width = c.height = 24;
	const ctx = c.getContext('2d')!;
	ctx.drawImage(img, 0, 0, 24, 24);
	const d = ctx.getImageData(0, 0, 24, 24).data;
	let r = 0, g = 0, b = 0, w = 0;
	for (let i = 0; i < d.length; i += 4) {
		const max = Math.max(d[i], d[i + 1], d[i + 2]), min = Math.min(d[i], d[i + 1], d[i + 2]);
		const weight = 1 + (max - min); // favour saturated pixels
		r += d[i] * weight; g += d[i + 1] * weight; b += d[i + 2] * weight; w += weight;
	}
	const dark = (v: number) => Math.round((v / w) * 0.55); // darken so white text stays readable
	return `rgb(${dark(r)}, ${dark(g)}, ${dark(b)})`;
}
