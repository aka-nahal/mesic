<script lang="ts">
	import { friendActivity } from '$lib/social';
	import type { FriendActivity } from '$lib/types';
	import { playback } from '$lib/playback.svelte';
	import Cover from './Cover.svelte';

	let items = $state<FriendActivity[]>([]);
	const ago = (at: number) => {
		const m = Math.max(0, Math.round((Date.now() / 1000 - at) / 60));
		return m < 1 ? 'just now' : `${m} min ago`;
	};
	$effect(() => {
		const load = () => friendActivity().then((x) => (items = x)).catch(() => {});
		load();
		const t = setInterval(load, 60_000);
		return () => clearInterval(t);
	});
</script>

{#if items.length}
	<section class="mb-6" aria-labelledby="friends-title">
		<h2 id="friends-title" class="mb-2 text-xl font-extrabold tracking-tight">Friend activity</h2>
		<ul class="space-y-1">
			{#each items as f (f.user_id)}
				<li>
					<button class="flex w-full items-center gap-3 rounded-xl px-1 py-2 text-left hover:bg-mist" onclick={() => playback.playTracks([f.track])} aria-label="Play {f.track.title}, {f.username} is listening">
						<Cover id={f.track.cover_id} size={96} class="h-10 w-10 shrink-0" />
						<span class="min-w-0 flex-1">
							<span class="block truncate text-sm"><span class="font-semibold">{f.username}</span> · {f.track.title}</span>
							<span class="block truncate text-xs text-muted">{f.track.artist}</span>
						</span>
						<span class="shrink-0 text-xs {f.playing_now ? 'text-pink-text' : 'text-muted'}">{f.playing_now ? '● Now' : ago(f.at)}</span>
					</button>
				</li>
			{/each}
		</ul>
	</section>
{/if}
