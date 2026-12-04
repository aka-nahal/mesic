// Connect: the WebSocket lives in Rust (src-tauri/src/ws.rs); this exposes its device list.
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
import type { DeviceInfo } from './types';

export const connect = $state({ devices: [] as DeviceInfo[], clockOffsetMs: 0 });

export async function initConnect() {
	await listen<DeviceInfo[]>('ws://devices', (e) => (connect.devices = e.payload));
	await listen<number>('ws://clock', (e) => (connect.clockOffsetMs = e.payload));
	await invoke('ws_connect');
}

/** Local Date.now() value for a server timestamp (for scheduled group starts). */
export const serverToLocal = (serverMs: number) => serverMs - connect.clockOffsetMs;
