<script lang="ts">
	// A friend listening right now: their song on its own artwork colours, and "Play along", which
	// starts the same song at the point they are at.
	import { playback } from '$lib/playback.svelte';
	import { usePalette } from '$lib/palette.svelte';
	import type { FriendActivity } from '$lib/types';
	import Avatar from '../Avatar.svelte';
	import Cover from '../Cover.svelte';
	import EqBars from '../EqBars.svelte';
	import Icon from '../Icon.svelte';

	let { f, fetchedAt }: { f: FriendActivity; /** performance.now() when `f` arrived. */ fetchedAt: number } = $props();
	const pal = usePalette(() => f.track.cover_id);
	const mine = $derived(playback.current?.id === f.track.id);

	async function playAlong() {
		if (mine) return void playback.toggle();
		await playback.playTracks([f.track], 0, false, { kind: 'friends', title: `${f.username}’s listening`, href: '/friends' });
		if (f.position_ms != null) {
			const at = f.position_ms + (performance.now() - fetchedAt);
			if (at > 1500 && at < f.track.duration_ms - 3000) await playback.seek(at);
		}
	}
</script>

<article class="card relative flex items-center gap-4 overflow-hidden p-4" style="{pal.vars}; background: linear-gradient(135deg, var(--pal-backdrop), var(--pal-deep)); border-color: color-mix(in srgb, var(--pal-glow) 25%, transparent)">
	<div class="pointer-events-none absolute -top-10 -right-10 h-36 w-36 rounded-full opacity-40 blur-2xl" style="background: var(--pal-glow)" aria-hidden="true"></div>
	<div class="relative shrink-0">
		<Cover id={f.track.cover_id} size={256} radius="art" class="h-[88px] w-[88px] shadow-card" alt="" />
		<span class="absolute -bottom-1.5 -left-1.5 rounded-full" style="box-shadow: 0 0 0 3px var(--pal-deep)"><Avatar name={f.username} size={30} /></span>
	</div>
	<div class="relative min-w-0 flex-1">
		<p class="flex items-center gap-2 text-overline tracking-[1.4px] uppercase text-fg"><EqBars size={10} playing={true} />{f.username}</p>
		<p class="mt-1 truncate text-title" title={f.track.title}>{f.track.title}</p>
		<a href="/artist/{f.track.artist_id}" class="block truncate text-body-sm text-fg-2 hover:text-fg hover:underline">{f.track.artist}</a>
	</div>
	<button
		type="button"
		class="play-btn play-btn-accent relative h-11 w-11 shrink-0"
		onclick={playAlong}
		aria-label={mine && playback.playing ? `Pause ${f.track.title}` : `Play along with ${f.username}: ${f.track.title}`}
		title="Play along"
	>
		<Icon name={mine && playback.playing ? 'pause' : 'play'} size={24} />
	</button>
</article>
