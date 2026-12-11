<script lang="ts">
	// A round stage button: a soft white disc (brighter and accent-tinted when active), with a 48 px
	// touch target on phones.
	import type { IconName } from '../Icon.svelte';
	import Icon from '../Icon.svelte';

	let {
		icon,
		label,
		title,
		size = 44,
		active,
		disabled = false,
		touch = false,
		onclick,
		...rest
	}: {
		icon: IconName;
		label: string;
		title?: string;
		size?: number;
		/** A toggle: shows pressed (undefined: not a toggle). */
		active?: boolean;
		disabled?: boolean;
		touch?: boolean;
		onclick?: (e: MouseEvent) => void;
		[k: string]: unknown;
	} = $props();
</script>

<button
	type="button"
	{...rest}
	class="sbtn press relative inline-grid shrink-0 place-items-center rounded-full {active ? 'on' : ''} {touch && size < 48 ? 'touch' : ''}"
	style="width: {size}px; height: {size}px"
	aria-label={label}
	title={title ?? label}
	aria-pressed={active === undefined ? undefined : active}
	{disabled}
	{onclick}
>
	<Icon name={icon} size={Math.round(size * 0.5)} />
</button>

<style>
	.sbtn {
		background: rgb(255 255 255 / 0.08);
		color: var(--m-fg);
		transition:
			background-color var(--dur-fast),
			color var(--dur-fast),
			transform var(--dur-instant) var(--ease-emphasized);
	}
	.sbtn:hover:not(:disabled) {
		background: rgb(255 255 255 / 0.16);
	}
	.sbtn:disabled {
		opacity: 0.35;
	}
	.sbtn.on {
		background: rgb(255 255 255 / 0.16);
		color: var(--m-accent-strong);
	}
	.sbtn.on::after {
		content: '';
		position: absolute;
		bottom: 4px;
		left: 50%;
		width: 4px;
		height: 4px;
		margin-left: -2px;
		border-radius: 999px;
		background: var(--m-accent);
	}
	.sbtn.touch::before {
		content: '';
		position: absolute;
		top: 50%;
		left: 50%;
		width: max(100%, 48px);
		height: max(100%, 48px);
		transform: translate(-50%, -50%);
		border-radius: 999px;
	}
</style>
