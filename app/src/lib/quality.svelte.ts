// Live streaming quality: the network in use, what plays now, the server's Original setting,
// Auto's step-down after stalls, and the choices per network (settings.quality). Playback asks
// `plan()` which tier to request and reports what it got; a change of choice, network or cap
// switches the current song mid-play (keeping its position).
import { api } from './api';
import { lowerTier, networkOf, resolveTier, type NetworkKind, type QualityFlags, type StreamQuality, type Tier, type TierChoice } from './quality';
import { persistSettings, settings } from './settings.svelte';

/** Two stalls within this window make Auto step down. */
export const STALL_WINDOW_MS = 30_000;
export const STALLS_TO_STEP_DOWN = 2;

type Connection = EventTarget & { type?: string; saveData?: boolean };
const connection = (): Connection | null => (typeof navigator !== 'undefined' ? ((navigator as { connection?: Connection }).connection ?? null) : null);

export const quality = $state({
	/** What the loaded track streams (null before anything loaded). */
	current: null as StreamQuality | null,
	/** A mid-song switch is loading. */
	switching: false,
	network: networkOf(connection()) as NetworkKind,
	/** The browser reports a connection type (otherwise Wi-Fi is assumed). */
	networkKnown: typeof connection()?.type === 'string',
	/** The browser asks to save data (Save-Data). */
	saveData: connection()?.saveData === true,
	/** The server allows `original` (GET /me). */
	originalAllowed: false,
	/** Auto's own limit after the stream stalled; cleared on a network change or reload. */
	autoCap: null as Tier | null
});

/** The choice in use on `network`. */
export const choiceFor = (network: NetworkKind): TierChoice => (network === 'mobile' ? settings.quality.mobile : settings.quality.wifi);

export interface Plan {
	tier: Tier;
	choice: TierChoice;
	network: NetworkKind;
	flags: QualityFlags;
}

/** The tier to request now, with the reasons it differs from the plain choice. */
export function plan(): Plan {
	const network = quality.network;
	const choice = choiceFor(network);
	const dataSaver = settings.quality.dataSaver && network === 'mobile';
	let tier = resolveTier(choice, network, { originalAllowed: quality.originalAllowed, dataSaver: settings.quality.dataSaver, autoCap: quality.autoCap });
	const plain = resolveTier(choice, network, { originalAllowed: true });
	const flags: QualityFlags = {};
	if (dataSaver) flags.dataSaver = true;
	else if (plain === 'original' && tier === 'high') flags.fellBack = true;
	else if (choice === 'auto' && quality.autoCap && tier === quality.autoCap && tier !== plain) flags.lowered = true;
	if (quality.saveData && tier !== 'low' && !dataSaver) {
		tier = 'low';
		flags.saveData = true;
	}
	return { tier, choice, network, flags };
}

// ---------- switching ----------
let switcher: (() => void) | null = null;
/** Playback registers how to reload the current song at the planned tier. */
export const onSwitch = (fn: () => void) => void (switcher = fn);

/** Reload the current song if the plan no longer matches what plays (or just relabel it). */
export function replan() {
	const cur = quality.current;
	if (!cur) return;
	const p = plan();
	const wanted = cur.unplayable && p.tier === 'original' ? 'high' : p.tier;
	if (wanted !== cur.tier) return switcher?.();
	quality.current = { ...cur, choice: p.choice, network: p.network, ...p.flags, unplayable: cur.unplayable };
}

export function setChoice(network: NetworkKind, choice: TierChoice) {
	if (choiceFor(network) === choice) return;
	settings.quality[network] = choice;
	persistSettings();
	if (network === quality.network) {
		quality.autoCap = null;
		replan();
	}
}

export function setDataSaver(on: boolean) {
	if (settings.quality.dataSaver === on) return;
	settings.quality.dataSaver = on;
	persistSettings();
	replan();
}

export function setOriginalAllowed(on: boolean) {
	if (quality.originalAllowed === on) return;
	quality.originalAllowed = on;
	replan();
}

/** Re-reads the server's Original setting (the selector does this when it opens). */
export async function refreshOriginalAllowed() {
	const s = await api.session().catch(() => null);
	if (s) setOriginalAllowed(s.allowOriginal);
}

// ---------- Auto steps down on stalls ----------
let stalls: number[] = [];
/** The stream stalled while playing. Returns true when Auto stepped down. */
export function reportStall(now = Date.now()): boolean {
	const cur = quality.current;
	if (!cur || cur.choice !== 'auto') return false;
	stalls = [...stalls.filter((t) => now - t < STALL_WINDOW_MS), now];
	if (stalls.length < STALLS_TO_STEP_DOWN) return false;
	stalls = [];
	const lower = lowerTier(cur.tier);
	if (!lower) return false;
	quality.autoCap = lower;
	replan();
	return true;
}

// ---------- network ----------
function onConnectionChange() {
	const c = connection();
	const n = networkOf(c);
	quality.networkKnown = typeof c?.type === 'string';
	quality.saveData = c?.saveData === true;
	quality.network = n;
	quality.autoCap = null;
	stalls = [];
	replan();
}

let watching = false;
/** Follow network changes (Network Information API, where the browser has it). */
export function watchNetwork() {
	if (watching) return;
	watching = true;
	connection()?.addEventListener?.('change', onConnectionChange);
}

/** Tests: reset the live state. */
export function resetQualityState() {
	quality.current = null;
	quality.switching = false;
	quality.network = 'wifi';
	quality.saveData = false;
	quality.originalAllowed = false;
	quality.autoCap = null;
	stalls = [];
}
