// Group play helpers mirroring the server rules (crates/server/src/ws/group.rs) so the UI only
// offers what the server will accept. The server still checks everything.
import type { GroupMember, GroupPermissions, Permission, PermissionPreset, QueueItem } from './types';

export const AUTOPLAY_ID = 'autoplay';

/** `GroupPermissions::preset` from crates/core. */
export function presetPermissions(p: PermissionPreset): GroupPermissions {
	const [skip, reorder, play_pause, max, guests]: [Permission, Permission, Permission, number, boolean] =
		p === 'party' ? ['everyone', 'everyone', 'everyone', 0, true]
		: p === 'democratic' ? ['vote', 'vote', 'vote', 10, false]
		: ['host_only', 'host_only', 'host_only', 5, false];
	return { add: 'everyone', skip, reorder, play_pause, max_queued_per_member: max, fair_queue: true, guests_can_control: guests };
}

/** Which preset (if any) a permission set equals. */
export function presetOf(p: GroupPermissions): PermissionPreset | null {
	for (const k of ['party', 'democratic', 'host_controls'] as const) {
		const q = presetPermissions(k);
		if ((Object.keys(q) as (keyof GroupPermissions)[]).every((f) => q[f] === p[f])) return k;
	}
	return null;
}

export type Allow = 'direct' | 'vote' | null;

/** Server `allow`: host always; guests only for `guestOk` actions unless guests_can_control. */
export function allow(m: GroupMember | undefined, p: Permission, perms: GroupPermissions, guestOk = false): Allow {
	if (!m) return null;
	if (m.is_host) return 'direct';
	if (m.is_guest && !guestOk && !perms.guests_can_control) return null;
	return p === 'host_only' ? null : p === 'everyone' ? 'direct' : 'vote';
}

/** Votes needed for a majority (strictly more than half). */
export const votesNeeded = (members: number) => Math.floor(members / 2) + 1;

/** Round-robin insert position (port of the server's `fair_index`). */
export function fairIndex(queue: Pick<QueueItem, 'added_by'>[], adder: string): number {
	const round = queue.filter((i) => i.added_by === adder).length;
	const seen = new Map<string, number>();
	let pos = 0;
	queue.forEach((it, idx) => {
		const c = seen.get(it.added_by) ?? 0;
		if (c <= round) pos = idx + 1;
		seen.set(it.added_by, c + 1);
	});
	return pos;
}

export interface QueueRow {
	item: QueueItem;
	/** 1 = the adder's first track in the queue, 2 = their second... (fair queue rounds). */
	round: number;
	/** First row of a new round: the UI draws a divider. */
	newRound: boolean;
	mine: boolean;
	autoplay: boolean;
	remove: Allow;
	move: Allow;
}

/** Queue as shown: rounds per adder (fair queue) and what this member may do with each row. */
export function displayQueue(queue: QueueItem[], me: GroupMember | undefined, perms: GroupPermissions): QueueRow[] {
	const seen = new Map<string, number>();
	let lastRound = 1;
	return queue.map((item, i) => {
		const round = (seen.get(item.added_by) ?? 0) + 1;
		seen.set(item.added_by, round);
		const newRound = perms.fair_queue && i > 0 && round > lastRound;
		lastRound = Math.max(lastRound, round);
		const mine = !!me && item.added_by === me.id;
		return {
			item,
			round,
			newRound,
			mine,
			autoplay: item.added_by === AUTOPLAY_ID,
			remove: mine ? 'direct' : allow(me, perms.reorder, perms),
			move: allow(me, perms.reorder, perms)
		};
	});
}

/** How many tracks `me` still may queue (null = unlimited). */
export function queueRoom(queue: QueueItem[], me: GroupMember | undefined, perms: GroupPermissions): number | null {
	if (!me || me.is_host || perms.max_queued_per_member === 0) return null;
	return Math.max(0, perms.max_queued_per_member - queue.filter((i) => i.added_by === me.id).length);
}

/** Skip button: a direct skip, a vote, or nothing. */
export function skipMode(me: GroupMember | undefined, perms: GroupPermissions): Allow {
	if (!me) return null;
	if (me.is_host) return 'direct';
	if (perms.skip === 'host_only') return null;
	return allow(me, perms.skip, perms);
}

const ENDED: Record<string, string> = {
	ended_by_host: 'The host ended the session',
	ended_by_admin: 'An admin ended the session',
	host_left: 'The host left',
	empty: 'Everyone left',
	max_length: 'The session reached its maximum length',
	kicked: 'You were removed from the session',
	left: 'You left the session',
	timeout: 'You were disconnected for too long'
};
export const endedText = (reason: string) => ENDED[reason] ?? 'The session ended';
