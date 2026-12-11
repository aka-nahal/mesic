// Liked state shared by every heart (track rows, player bar, Now Playing, the stage). Track
// objects are snapshots (the queue holds its own copies), so a change made in one place is kept
// here by track id and every view reads it from here.
import { api } from './api';
import { toastError } from './toast.svelte';
import type { Id } from './types';

const overrides = $state<Record<Id, boolean>>({});

/** Whether `t` is liked: the latest change made in this session, else what the server sent. */
export const isLiked = (t: { id: Id; liked?: boolean | null } | null | undefined): boolean => (t ? (overrides[t.id] ?? !!t.liked) : false);

/** Like or unlike `t` (optimistic; put back and reported if the server refuses). */
export async function toggleLike(t: { id: Id; liked?: boolean | null }): Promise<void> {
	const id = t.id, v = !isLiked(t);
	overrides[id] = v;
	try {
		await api.setLiked(id, v);
	} catch (e) {
		if (overrides[id] === v) overrides[id] = !v;
		toastError(e);
	}
}
