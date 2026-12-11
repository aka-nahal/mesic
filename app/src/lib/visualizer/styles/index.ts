// The visualizer styles. Each draws one frame from the engine onto a 2D canvas in CSS pixels,
// keeps its gradients between frames (rebuilt only when the size, the palette or the layout
// changes) and allocates nothing per frame.
//
// Text on the stage (title, lyrics, up next) always reads: a style keeps out of the `text` rects
// where it can, and fades to TEXT_DIM behind them where it can't.
import type { VisualizerStyle } from '../settings.svelte';
import { BarsStyle } from './bars';
import { EmbersStyle } from './embers';
import { HaloStyle } from './halo';
import { RibbonsStyle } from './ribbons';

export * from './common';
import type { Painter } from './common';

export function createPainter(style: VisualizerStyle, o: { lowPower?: boolean } = {}): Painter {
	switch (style) {
		case 'bars':
			return new BarsStyle();
		case 'ribbons':
			return new RibbonsStyle();
		case 'embers':
			return new EmbersStyle(o.lowPower ? 200 : 360);
		default:
			return new HaloStyle();
	}
}

