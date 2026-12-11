// Quality model: per-network tier choices, the tier resolution policy and what is actually
// playing (tier, codec, bitrate). Same model, numbers and words as the app
// (client/lib/core/player/quality.dart, core/models/tier.dart). Pure: the live state is in
// quality.svelte.ts.
import type { StreamUrl, Tier } from './types';

export type { Tier };
/** What the user picked: a fixed tier, or `auto` (decided per network). */
export type TierChoice = 'auto' | Tier;
/** The connection that decides which choice applies. */
export type NetworkKind = 'wifi' | 'mobile';

export const TIERS: readonly Tier[] = ['low', 'normal', 'high', 'original'];
export const CHOICES: readonly TierChoice[] = ['auto', 'low', 'normal', 'high', 'original'];

/** Nominal AAC bitrate; null for `original` (whatever the source file is). */
export const TIER_KBPS: Record<Tier, number | null> = { low: 96, normal: 160, high: 256, original: null };

export const TIER_LABEL: Record<Tier, string> = { low: 'Low', normal: 'Normal', high: 'High', original: 'Original' };
export const choiceLabel = (c: TierChoice) => (c === 'auto' ? 'Auto' : TIER_LABEL[c]);
export const NETWORK_LABEL: Record<NetworkKind, string> = { wifi: 'Wi-Fi', mobile: 'Mobile data' };

export const isTier = (v: unknown): v is Tier => typeof v === 'string' && (TIERS as readonly string[]).includes(v);
export const isChoice = (v: unknown): v is TierChoice => v === 'auto' || isTier(v);
export const parseChoice = (v: unknown, fallback: TierChoice = 'auto'): TierChoice => (isChoice(v) ? v : fallback);

/** What `Auto` means on each network. */
export const autoTier = (n: NetworkKind): Tier => (n === 'mobile' ? 'normal' : 'high');

const rank = (t: Tier) => TIERS.indexOf(t);

export interface ResolveOptions {
	/** The server allows `original` (admin setting); otherwise it falls back to High. */
	originalAllowed?: boolean;
	/** Caps mobile data at Low. */
	dataSaver?: boolean;
	/** Auto's own limit after the stream stalled (applies to `auto` only). */
	autoCap?: Tier | null;
}

/** The tier to stream with `choice` on `network`. */
export function resolveTier(choice: TierChoice, network: NetworkKind, o: ResolveOptions = {}): Tier {
	let t: Tier = choice === 'auto' ? autoTier(network) : choice;
	if (t === 'original' && o.originalAllowed === false) t = 'high';
	if (choice === 'auto' && o.autoCap && rank(o.autoCap) < rank(t)) t = o.autoCap;
	if (o.dataSaver && network === 'mobile') t = 'low';
	return t;
}

/** One tier lower (Auto's step down after stalls); null below Low. */
export function lowerTier(t: Tier): Tier | null {
	return t === 'original' ? 'high' : t === 'high' ? 'normal' : t === 'normal' ? 'low' : null;
}

/** Megabytes per hour of listening at `kbps`. */
export const megabytesPerHour = (kbps: number) => Math.round((kbps * 3600) / 8 / 1000);

/** "≈ 115 MB per hour"; originals without a known bitrate get the typical lossless range. */
export function dataPerHourLabel(tier: Tier, kbps?: number | null): string {
	const k = kbps ?? TIER_KBPS[tier];
	if (k == null) return '≈ 250–700 MB per hour';
	const mb = megabytesPerHour(k);
	return mb >= 1000 ? `≈ ${(mb / 1000).toFixed(1)} GB per hour` : `≈ ${mb} MB per hour`;
}

/** Plain-language description of a choice for selectors. */
export function choiceDescription(c: TierChoice): string {
	switch (c) {
		case 'auto':
			return 'Picks for the connection: High on Wi-Fi, Normal on mobile data. Steps down if the stream stalls.';
		case 'low':
			return 'Saves data. Fine for speech, earbuds and noisy places.';
		case 'normal':
			return 'Good everyday quality at a modest data cost.';
		case 'high':
			return 'Near-transparent AAC for good headphones and speakers.';
		case 'original':
			return 'The untouched source file. Lossless when your library is.';
	}
}

/** "Adaptive", "96 kbps", "160 kbps", "256 kbps", "Source" (selector subtitles). */
export const choiceBitrateLabel = (c: TierChoice) => (c === 'auto' ? 'Adaptive' : c === 'original' ? 'Source' : `${TIER_KBPS[c]} kbps`);

/** "44.1 kHz", "48 kHz", "96 kHz". */
export function sampleRateLabel(hz: number): string {
	const k = hz / 1000;
	return k === Math.round(k) ? `${Math.round(k)} kHz` : `${k.toFixed(1)} kHz`;
}

/** MIME type to ask the browser about for a source codec ('' when browsers can't play it). */
export function codecMime(codec: string | null | undefined): string {
	switch ((codec ?? '').toUpperCase()) {
		case 'FLAC':
			return 'audio/flac';
		case 'ALAC':
			return 'audio/mp4; codecs="alac"';
		case 'MP3':
			return 'audio/mpeg';
		case 'AAC':
			return 'audio/mp4';
		case 'OPUS':
			return 'audio/ogg; codecs=opus';
		case 'VORBIS':
			return 'audio/ogg';
		case 'WAV':
			return 'audio/wav';
		case 'AIFF':
			return 'audio/aiff';
		default:
			return '';
	}
}

const LOSSLESS = new Set(['FLAC', 'ALAC', 'WAV', 'AIFF', 'APE', 'WAVPACK', 'DSD']);

/** What is actually playing: shown by the quality chip and the selector. */
export interface StreamQuality {
	tier: Tier;
	choice: TierChoice;
	network: NetworkKind;
	/** "AAC", "FLAC", "MP3", ... ("…" while unknown for an original). */
	codec: string;
	kbps: number | null;
	sampleRate: number | null;
	/** Original isn't allowed on this server, so High plays. */
	fellBack?: boolean;
	/** Auto stepped below its usual tier because the stream stalled. */
	lowered?: boolean;
	/** The data saver capped this stream at Low. */
	dataSaver?: boolean;
	/** The browser asked to save data (Save-Data), so Low plays. */
	saveData?: boolean;
	/** This browser can't play the original's codec (named here), so High plays. */
	unplayable?: string;
}

export interface QualityFlags {
	fellBack?: boolean;
	lowered?: boolean;
	dataSaver?: boolean;
	saveData?: boolean;
	unplayable?: string;
}

/** Quality of a stream from what the server said about it (older servers: from the tier). */
export function fromStream(url: Pick<StreamUrl, 'tier' | 'codec' | 'bitrate_kbps' | 'sample_rate'> | null, tier: Tier, choice: TierChoice, network: NetworkKind, flags: QualityFlags = {}): StreamQuality {
	const t = url?.tier && isTier(url.tier) ? url.tier : tier;
	const codec = url?.codec || (t === 'original' ? '…' : 'AAC');
	return { tier: t, choice, network, codec, kbps: url?.bitrate_kbps ?? TIER_KBPS[t], sampleRate: url?.sample_rate ?? null, ...flags };
}

export const isLossless = (q: StreamQuality) => LOSSLESS.has(q.codec.toUpperCase());

/** "AAC 256 kbps", "FLAC". */
export const summary = (q: StreamQuality) => (q.kbps == null ? q.codec : `${q.codec} ${q.kbps} kbps`);

/** Everything known: "High · AAC 256 kbps · 44.1 kHz", "Original · FLAC 96 kHz · 2116 kbps". */
export function detail(q: StreamQuality): string {
	const rate = q.sampleRate ? sampleRateLabel(q.sampleRate) : null;
	if (q.tier === 'original') {
		if (q.codec === '…') return 'Original · checking the file…';
		const head = rate ? `Original · ${q.codec} ${rate}` : `Original · ${q.codec}`;
		return q.kbps == null ? head : `${head} · ${q.kbps} kbps`;
	}
	return [TIER_LABEL[q.tier], summary(q), rate].filter(Boolean).join(' · ');
}

/** Why this tier plays when it isn't what the choice usually gives (null when it is). */
export function reason(q: StreamQuality): string | null {
	if (q.unplayable) return `This browser can't play ${q.unplayable} files, so High plays instead.`;
	if (q.fellBack) return "Original isn't allowed on this server, so High plays instead.";
	if (q.saveData) return 'Your browser asked to save data.';
	if (q.dataSaver) return 'Data saver keeps mobile data at Low.';
	if (q.lowered) return 'Auto stepped down because the stream was stalling.';
	return null;
}

/** Short chip text: "HIGH", "LOSSLESS", "AUTO · HIGH". */
export function badge(q: StreamQuality): string {
	const t = isLossless(q) ? 'LOSSLESS' : TIER_LABEL[q.tier].toUpperCase();
	return q.choice === 'auto' ? `AUTO · ${t}` : t;
}

/** The chip's label: the badge, or with `short` only the tier, "SWITCHING" while switching. */
export function chipLabel(q: StreamQuality | null, o: { switching?: boolean; short?: boolean } = {}): string {
	if (!q) return 'QUALITY';
	if (o.switching) return 'SWITCHING';
	if (!o.short) return badge(q);
	return isLossless(q) ? 'LOSSLESS' : TIER_LABEL[q.tier].toUpperCase();
}

/** Codec details after the badge: "FLAC · 96 kHz", "AAC 256 kbps". */
export function chipDetail(q: StreamQuality): string {
	if (q.codec === '…') return 'checking…';
	if (q.tier === 'original') return [q.codec, q.sampleRate ? sampleRateLabel(q.sampleRate) : null].filter(Boolean).join(' · ');
	return summary(q);
}

/** Icon name (Icon.svelte) for the chip and the "now streaming" card. */
export function qualityIcon(q: StreamQuality | null): 'lossless' | 'data-saver' | 'trending-down' | 'album' | 'hq' {
	if (!q) return 'hq';
	if (isLossless(q)) return 'lossless';
	if (q.dataSaver || q.saveData) return 'data-saver';
	if (q.lowered) return 'trending-down';
	if (q.tier === 'original') return 'album';
	return 'hq';
}

/** Old settings (`wifiTier`/`mobileTier`) → per-network choices. The old defaults become Auto. */
export function migrateQuality(old: { wifiTier?: unknown; mobileTier?: unknown }): { wifi: TierChoice; mobile: TierChoice } {
	const pick = (v: unknown, oldDefault: Tier): TierChoice => (isTier(v) && v !== oldDefault ? v : 'auto');
	return { wifi: pick(old.wifiTier, 'high'), mobile: pick(old.mobileTier, 'normal') };
}

/** Network kind from the Network Information API (`cellular` → mobile; unknown counts as Wi-Fi). */
export function networkOf(conn: { type?: string } | null | undefined): NetworkKind {
	return conn?.type === 'cellular' ? 'mobile' : 'wifi';
}
