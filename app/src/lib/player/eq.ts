// Equalizer bands and presets (desktop engine: 10 peaking filters, see src-tauri/src/audio_dsp.rs).

export const EQ_BANDS = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000] as const;
export const EQ_MAX_DB = 12;

export const EQ_PRESETS = {
	flat: { label: 'Flat', gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0] },
	bass: { label: 'Bass boost', gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0] },
	treble: { label: 'Treble boost', gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6] },
	vocal: { label: 'Vocal', gains: [-2, -2, -1, 1, 3, 4, 3, 1, 0, -1] },
	rock: { label: 'Rock', gains: [5, 4, 2, -1, -2, -1, 1, 3, 4, 5] },
	pop: { label: 'Pop', gains: [-1, 1, 3, 4, 3, 0, -1, -1, 0, 1] },
	classical: { label: 'Classical', gains: [3, 2, 1, 0, 0, 0, 0, 1, 2, 3] },
	loudness: { label: 'Loudness', gains: [6, 4, 2, 0, -1, -1, 0, 2, 4, 5] }
} as const;

export type EqPreset = keyof typeof EQ_PRESETS | 'custom';

const clampDb = (v: unknown) => {
	const n = Number(v);
	return Number.isFinite(n) ? Math.max(-EQ_MAX_DB, Math.min(EQ_MAX_DB, n)) : 0;
};

/** Gains for a preset; 'custom' (or an unknown name) uses `custom`, sanitized to 10 bands. */
export function eqGains(preset: string, custom: readonly number[] = []): number[] {
	const p = EQ_PRESETS[preset as keyof typeof EQ_PRESETS];
	if (p) return [...p.gains];
	return EQ_BANDS.map((_, i) => clampDb(custom[i]));
}

export const bandLabel = (hz: number) => (hz >= 1000 ? `${hz / 1000}k` : `${hz}`);
