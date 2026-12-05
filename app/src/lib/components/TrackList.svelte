<script lang="ts">
	import { api, fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { downloads } from '$lib/downloads.svelte';
	import type { Playlist, Track } from '$lib/types';
	import { radio } from '$lib/discovery';
	import { share } from '$lib/social';
	import { ui } from '$lib/ui.svelte';
	import { toast } from '$lib/toast.svelte';
	import Icon from './Icon.svelte';
	import Cover from './Cover.svelte';
	import { isTauri } from '$lib/platform';

	let { tracks, onremove, recommended }: { tracks: Track[]; onremove?: (position: number) => void; recommended?: boolean[] } = $props();

	async function startRadio(t: Track) {
		const more = await radio({ track: t.id }, [t.id]);
		if (!more.length) return toast('No radio for this song yet');
		await playback.playTracks([t, ...more.filter((x) => x.id !== t.id)]);
	}
	let menu = $state<number | null>(null);
	let liked = $state<Record<number, boolean>>({});
	let lists = $state<Playlist[] | null>(null);
	const isLiked = (t: Track) => liked[t.id] ?? t.liked;

	async function like(t: Track) {
		const v = !isLiked(t);
		liked[t.id] = v;
		await api.setLiked(t.id, v).catch(() => (liked[t.id] = !v));
	}
	function close() {
		menu = null;
		lists = null;
	}
</script>

<ul class="space-y-1">
	{#each tracks as t, i (t.id + ':' + i)}
		{@const cur = playback.current?.id === t.id}
		<li class="group flex items-center gap-1 rounded-2xl p-1.5 pr-1 transition-colors {cur ? 'bg-mist' : 'hover:bg-mist'}">
			<button class="flex min-w-0 flex-1 items-center gap-3 rounded-xl text-left" onclick={() => playback.playTracks(tracks, i)} aria-label="Play {t.title}">
				<span class="relative shrink-0">
					<Cover id={t.cover_id} size={96} class="h-12 w-12 shadow-pink" />
					{#if cur}
						<span class="absolute inset-0 flex items-end justify-center gap-[3px] rounded-xl bg-primary/80 pb-3" aria-hidden="true">
							{#each [0, 1, 2] as b (b)}<span class="eq w-[3px] rounded-full bg-white {playback.isPlaying ? '' : 'paused'}" style="animation-delay: {b * -0.35}s"></span>{/each}
						</span>
					{/if}
				</span>
				<span class="min-w-0 flex-1">
					<span class="block truncate font-semibold {cur ? 'text-pink-text' : ''}">{t.title}</span>
					<span class="flex items-center gap-1 truncate text-xs text-muted">
						{#if recommended?.[i]}<span class="rounded-full bg-tint px-1.5 text-[10px] font-bold text-sea uppercase" title="Recommended by smart shuffle">Rec</span>{/if}
						{#if downloads.isDone(t.id)}<span class="text-pink-text" title="Downloaded"><Icon name="download" size={12} /><span class="sr-only">Downloaded</span></span>{/if}
						{t.artist} · {fmtTime(t.duration_ms)}
					</span>
				</span>
			</button>
			<button onclick={() => like(t)} aria-label={isLiked(t) ? 'Unlike' : 'Like'} aria-pressed={isLiked(t)} class="rounded-full p-2 transition-colors hover:bg-tint {isLiked(t) ? 'text-primary' : 'text-muted'}">
				<Icon name="heart" size={20} />
			</button>
			<div class="relative">
				<button onclick={() => (menu === i ? close() : (menu = i))} aria-label="More options for {t.title}" aria-expanded={menu === i} class="rounded-full p-2 text-muted transition-colors hover:bg-tint hover:text-sea">
					<Icon name="more" size={20} />
				</button>
				{#if menu === i}
					<div class="absolute right-0 z-20 max-h-72 w-52 overflow-y-auto rounded-2xl border border-line bg-white p-1.5 text-sm shadow-pink-lg">
						{#if lists}
							{#each lists as p (p.id)}
								<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { api.playlistAdd(p.id, [t.id]); close(); }}>{p.name}</button>
							{:else}
								<p class="px-3 py-2 text-muted">No playlists</p>
							{/each}
						{:else}
							<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { playback.playNext([t]); close(); }}>Play next</button>
							<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { playback.enqueue([t]); close(); }}>Add to queue</button>
							<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={async () => (lists = await api.playlists())}>Add to playlist…</button>
							<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { void startRadio(t); close(); }}>Start radio</button>
							{#if isTauri}<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { ui.startGroup = { trackIds: [t.id], title: t.title }; close(); }}>Start group session</button>{/if}
							<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { void share('track', t.id); close(); }}>Share</button>
							{#if !isTauri}
								<!-- Downloads need the app. -->
							{:else if downloads.byId.has(t.id)}
								<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { downloads.remove([t.id]); close(); }}>Remove download</button>
							{:else}
								<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { downloads.add([t]); close(); }}>Download</button>
							{/if}
							<a class="block rounded-xl px-3 py-2 hover:bg-mist hover:text-sea" href="/album/{t.album_id}">Go to album</a>
							{#if onremove}
								<button class="block w-full rounded-xl px-3 py-2 text-left hover:bg-mist hover:text-sea" onclick={() => { onremove(i); close(); }}>Remove from playlist</button>
							{/if}
						{/if}
					</div>
				{/if}
			</div>
		</li>
	{/each}
</ul>


<style>
	.eq {
		height: 14px;
		transform-origin: bottom;
		animation: eq 0.9s ease-in-out infinite alternate;
	}
	.eq.paused {
		animation-play-state: paused;
	}
	@keyframes eq {
		from { transform: scaleY(0.25); }
		to { transform: scaleY(1); }
	}
	@media (prefers-reduced-motion: reduce) {
		.eq { animation: none; transform: scaleY(0.6); }
	}
</style>
