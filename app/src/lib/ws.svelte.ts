// The WebSocket lives in Rust (src-tauri/src/ws.rs); this is its frontend side: connection
// state, the clock offset (server − local) and a small message bus for Connect and group play.
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
import { toastError } from './toast.svelte';
import type { ClientMsg, DeviceInfo, ServerMsg } from './types';

export const ws = $state({
	connected: false,
	/** This device's id (from Welcome). */
	deviceId: '',
	/** server − local in ms; `clockKnown` once at least one probe came back. */
	offsetMs: 0,
	rttMs: 0,
	clockKnown: false,
	devices: [] as DeviceInfo[]
});

type Handler<T extends ServerMsg['type']> = (m: Extract<ServerMsg, { type: T }>) => void;
const handlers = new Map<string, ((m: ServerMsg) => void)[]>();
const statusHandlers: ((up: boolean) => void)[] = [];

export function on<T extends ServerMsg['type']>(type: T, fn: Handler<T>) {
	const list = handlers.get(type) ?? [];
	list.push(fn as (m: ServerMsg) => void);
	handlers.set(type, list);
}
export const onStatus = (fn: (up: boolean) => void) => statusHandlers.push(fn);

/** Feeds a message to the handlers (also used by tests and the guest flow). */
export function dispatch(m: ServerMsg) {
	if (m.type === 'welcome') ws.deviceId = m.device_id;
	// Refusals (session_full, forbidden, rate_limited...) are shown as toasts.
	if (m.type === 'error') toastError(m);
	for (const fn of handlers.get(m.type) ?? []) fn(m);
}

let listening: Promise<void> | null = null;
/** Subscribes to the Rust events once. */
export function listenWs() {
	listening ??= (async () => {
		await listen<boolean>('ws://status', (e) => {
			ws.connected = e.payload;
			for (const fn of statusHandlers) fn(e.payload);
		});
		await listen<{ offset_ms: number; rtt_ms: number }>('ws://clock', (e) => {
			ws.offsetMs = e.payload.offset_ms;
			ws.rttMs = e.payload.rtt_ms;
			ws.clockKnown = true;
		});
		await listen<DeviceInfo[]>('ws://devices', (e) => (ws.devices = e.payload));
		await listen<ServerMsg>('ws://message', (e) => dispatch(e.payload));
	})();
	return listening;
}

/** Account connection (guests connect through `guest_join`). */
export async function connectWs() {
	await listenWs();
	await invoke('ws_connect');
}

export const send = (msg: ClientMsg) => invoke<void>('ws_send', { msg });

/** Server clock now (ms). */
export const serverNow = () => Date.now() + ws.offsetMs;
/** Local Date.now() value for a server timestamp. */
export const serverToLocal = (serverMs: number) => serverMs - ws.offsetMs;
