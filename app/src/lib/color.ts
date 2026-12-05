/** Dominant-ish color of an image (average of the more saturated pixels), darkened for backgrounds. */
const SIZE = 32;
let canvas: HTMLCanvasElement | null = null;
let ctx: CanvasRenderingContext2D | null = null;
let img: HTMLImageElement | null = null;
/** One canvas and one image for every call, so calls take turns. */
let queue: Promise<unknown> = Promise.resolve();

export function dominantColor(src: string): Promise<string> {
	const run = queue.then(() => measure(src));
	queue = run.catch(() => {});
	return run;
}

async function measure(src: string): Promise<string> {
	if (!ctx) {
		canvas = document.createElement('canvas');
		canvas.width = canvas.height = SIZE;
		ctx = canvas.getContext('2d', { willReadFrequently: true })!;
		img = new Image();
	}
	img!.src = src;
	await img!.decode();
	ctx.clearRect(0, 0, SIZE, SIZE);
	ctx.drawImage(img!, 0, 0, SIZE, SIZE);
	img!.removeAttribute('src');
	const d = ctx.getImageData(0, 0, SIZE, SIZE).data;
	let r = 0, g = 0, b = 0, w = 0;
	for (let i = 0; i < d.length; i += 4) {
		const max = Math.max(d[i], d[i + 1], d[i + 2]), min = Math.min(d[i], d[i + 1], d[i + 2]);
		const weight = 1 + (max - min); // favour saturated pixels
		r += d[i] * weight; g += d[i + 1] * weight; b += d[i + 2] * weight; w += weight;
	}
	const dark = (v: number) => Math.round((v / w) * 0.55); // darken so white text stays readable
	return `rgb(${dark(r)}, ${dark(g)}, ${dark(b)})`;
}
