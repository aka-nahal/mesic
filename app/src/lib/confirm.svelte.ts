// In-app replacement for window.confirm(): `if (await ask({ title: 'Leave?' })) …`.
// One dialog at a time (ConfirmDialog.svelte, mounted by the root layout).

export interface ConfirmOptions {
	title: string;
	message?: string;
	/** Label of the confirming button (default "OK"). */
	confirm?: string;
	cancel?: string;
	/** Destructive action: the confirm button is red. */
	danger?: boolean;
}

export const confirmState = $state({ open: false, opts: { title: '' } as ConfirmOptions });
let pending: ((ok: boolean) => void) | null = null;

export function ask(opts: ConfirmOptions): Promise<boolean> {
	pending?.(false);
	confirmState.opts = opts;
	confirmState.open = true;
	return new Promise((resolve) => (pending = resolve));
}

export function answer(ok: boolean) {
	const p = pending;
	pending = null;
	confirmState.open = false;
	p?.(ok);
}
