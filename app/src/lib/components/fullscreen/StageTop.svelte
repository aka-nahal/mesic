<script lang="ts">
	// The stage's top bar: where the music plays from on the left; the Ambient pill, the style
	// button and the exit button on the right.
	import { exitFullscreen } from '$lib/fullscreen.svelte';
	import { playback } from '$lib/playback.svelte';
	import type { PlayFromKind } from '$lib/types';
	import AmbientPill from './AmbientPill.svelte';
	import StageButton from './StageButton.svelte';

	let { ambient, showStyle, touch = false, onstyle }: { ambient: boolean; showStyle: boolean; touch?: boolean; onstyle: () => void } = $props();

	const KIND: Record<PlayFromKind, string> = {
		album: 'album', playlist: 'playlist', mix: 'mix', artist: 'artist', search: 'search', liked: 'your library',
		radio: 'radio', history: 'history', friends: 'friends', home: 'home', queue: 'queue'
	};
	const from = $derived(playback.from);
	const overline = $derived(from ? `Playing from ${KIND[from.kind] ?? from.kind}` : 'Now playing');
	const name = $derived(from?.title ?? playback.current?.album ?? '');
</script>

<div class="flex h-full items-center gap-2">
	<div class="min-w-0 flex-1">
		<p class="text-overline text-fg/62 uppercase">{overline}</p>
		{#if name}<p class="mt-0.5 truncate text-label text-fg">{name}</p>{/if}
	</div>
	{#if showStyle}
		{#if ambient}<AmbientPill />{/if}
		<StageButton icon="sparkle" label="Visualizer style" title="Visualizer style (V)" onclick={onstyle} data-style-button />
	{/if}
	<StageButton icon="fullscreen-exit" label="Exit full screen" title="Exit full screen (Esc)" {touch} onclick={exitFullscreen} />
</div>
