// Visualizer settings, kept on this device (localStorage['mesic.visualizer']): on, style, calm
// (reduce motion), and whether full screen takes the whole screen (lib/fullscreen reads that).

export type VisualizerStyle = 'halo' | 'bars' | 'ribbons' | 'embers';
export const STYLES: readonly VisualizerStyle[] = ['halo', 'bars', 'ribbons', 'embers'];
export const STYLE_LABEL: Record<VisualizerStyle, string> = { halo: 'Halo', bars: 'Bars', ribbons: 'Ribbons', embers: 'Embers' };

export interface VisualizerSettings {
	on: boolean;
	style: VisualizerStyle;
	calm: boolean;
	osFullscreen: boolean;
}

const KEY = 'mesic.visualizer';
export const defaultVisualizer = (): VisualizerSettings => ({ on: true, style: 'halo', calm: false, osFullscreen: true });

/** Stored value (any shape) → settings. A style the web lacks (Aurora) falls back to Halo. */
export function parseVisualizer(raw: unknown): VisualizerSettings {
	const d = defaultVisualizer();
	if (!raw || typeof raw !== 'object') return d;
	const r = raw as Record<string, unknown>;
	return {
		on: typeof r.on === 'boolean' ? r.on : d.on,
		style: (STYLES as readonly unknown[]).includes(r.style) ? (r.style as VisualizerStyle) : 'halo',
		calm: typeof r.calm === 'boolean' ? r.calm : d.calm,
		osFullscreen: typeof r.osFullscreen === 'boolean' ? r.osFullscreen : d.osFullscreen
	};
}

function read(): VisualizerSettings {
	try {
		return parseVisualizer(JSON.parse(localStorage.getItem(KEY) ?? 'null'));
	} catch {
		return defaultVisualizer();
	}
}

export const visualizer = $state<VisualizerSettings>(typeof localStorage === 'undefined' ? defaultVisualizer() : read());

export function saveVisualizer() {
	try {
		localStorage.setItem(KEY, JSON.stringify($state.snapshot(visualizer)));
	} catch {
		/* private mode: the choice lasts this visit */
	}
}

/** The six choices in order: the looks, then Off (null). */
export const STYLE_CHOICES: readonly (VisualizerStyle | null)[] = [...STYLES, null];

/** Pick a look (null: visualizer off). */
export function chooseStyle(s: VisualizerStyle | null) {
	if (s === null) visualizer.on = false;
	else {
		visualizer.on = true;
		visualizer.style = s;
	}
	saveVisualizer();
}

/** V / Shift+V: the next or previous choice, Off included. */
export function cycleStyle(dir: 1 | -1) {
	const cur = visualizer.on ? STYLE_CHOICES.indexOf(visualizer.style) : STYLE_CHOICES.length - 1;
	const n = STYLE_CHOICES.length;
	chooseStyle(STYLE_CHOICES[(cur + dir + n) % n]);
}
