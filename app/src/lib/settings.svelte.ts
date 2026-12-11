import { migrateQuality, parseChoice, type TierChoice } from './quality';
import { restOr } from './rest';
import { load, save } from './store';

export type ThemeChoice = 'dark' | 'light' | 'system';

export interface QualitySettings {
	wifi: TierChoice;
	mobile: TierChoice;
	/** Keep mobile data at Low. */
	dataSaver: boolean;
}

export interface Settings {
	/** Streaming quality per network. */
	quality: QualitySettings;
	volume: number;
	/** Keep playing similar songs when the queue ends. */
	autoplay: boolean;
	/** The user flipped the autoplay toggle; until then the server's default applies. */
	autoplaySet: boolean;
	/** First-run quick setup was shown (or skipped) on this device; signed-in upgrades count as done. */
	onboarded: boolean;
	/** Dark by default, like the app. */
	theme: ThemeChoice;
	/** Pure black surfaces (dark theme only). */
	trueBlack: boolean;
}

export const defaultSettings = (): Settings => ({
	quality: { wifi: 'auto', mobile: 'auto', dataSaver: false },
	volume: 1,
	autoplay: true,
	autoplaySet: false,
	onboarded: false,
	theme: 'dark',
	trueBlack: false
});

/** Stored settings (any version) → current shape. Old `wifiTier`/`mobileTier` become `quality`. */
export function migrateSettings(raw: Record<string, unknown>): Settings {
	const d = defaultSettings();
	const out: Settings = { ...d };
	const q = raw.quality as Partial<Record<keyof QualitySettings, unknown>> | undefined;
	if (q && typeof q === 'object') {
		out.quality = { wifi: parseChoice(q.wifi), mobile: parseChoice(q.mobile), dataSaver: q.dataSaver === true };
	} else if ('wifiTier' in raw || 'mobileTier' in raw) {
		out.quality = { ...migrateQuality(raw), dataSaver: false };
	}
	if (typeof raw.volume === 'number' && Number.isFinite(raw.volume)) out.volume = Math.min(1, Math.max(0, raw.volume));
	if (typeof raw.autoplay === 'boolean') out.autoplay = raw.autoplay;
	if (typeof raw.autoplaySet === 'boolean') out.autoplaySet = raw.autoplaySet;
	if (typeof raw.onboarded === 'boolean') out.onboarded = raw.onboarded;
	if (raw.theme === 'dark' || raw.theme === 'light' || raw.theme === 'system') out.theme = raw.theme;
	if (typeof raw.trueBlack === 'boolean') out.trueBlack = raw.trueBlack;
	return out;
}

export const settings = $state(migrateSettings(load<Record<string, unknown>>('mesic.settings', {})));
export const persistSettings = () => save('mesic.settings', $state.snapshot(settings));

/** Server-wide defaults (GET /recommend/settings); a choice the user made wins. */
export function applyServerDefaults(r: { autoplay_default?: unknown } | null) {
	if (r && typeof r.autoplay_default === 'boolean' && !settings.autoplaySet) settings.autoplay = r.autoplay_default;
}
export const loadServerDefaults = () =>
	restOr<{ autoplay_default?: unknown } | null>(null, 'GET', 'recommend/settings').then(applyServerDefaults).catch(() => {});
