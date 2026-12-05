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

<ul>
	{#each tracks as t, i (t.id + ':' + i)}
		<li class="flex items-center gap-2 rounded px-1 py-2 hover:bg-neutral-900">
			<button class="min-w-0 flex-1 text-left" onclick={() => playback.playTracks(tracks, i)} aria-label="Play {t.title}">
				<div class="truncate {playback.current?.id === t.id ? 'text-lime-400' : ''}">{t.title}</div>
				<div class="flex items-center gap-1 truncate text-xs text-neutral-400">
					{#if recommended?.[i]}<span class="rounded bg-lime-400/15 px-1 text-[10px] font-semibold text-lime-300 uppercase" title="Recommended by smart shuffle">Rec</span>{/if}
					{#if downloads.isDone(t.id)}<span class="text-lime-400" title="Downloaded"><Icon name="download" size={12} /><span class="sr-only">Downloaded</span></span>{/if}
					{t.artist} · {fmtTime(t.duration_ms)}
				</div>
			</button>
			<button onclick={() => like(t)} aria-label={isLiked(t) ? 'Unlike' : 'Like'} aria-pressed={isLiked(t)} class="p-2 {isLiked(t) ? 'text-lime-400' : 'text-neutral-500'}">
				<Icon name="heart" size={20} />
			</button>
			<div class="relative">
				<button onclick={() => (menu === i ? close() : (menu = i))} aria-label="More options for {t.title}" aria-expanded={menu === i} class="p-2 text-neutral-400">
					<Icon name="more" size={20} />
				</button>
				{#if menu === i}
					<div class="absolute right-0 z-20 max-h-72 w-48 overflow-y-auto rounded bg-neutral-800 py-1 text-sm shadow-lg">
						{#if lists}
							{#each lists as p (p.id)}
								<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { api.playlistAdd(p.id, [t.id]); close(); }}>{p.name}</button>
							{:else}
								<p class="px-3 py-2 text-neutral-400">No playlists</p>
							{/each}
						{:else}
							<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { playback.playNext([t]); close(); }}>Play next</button>
							<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { playback.enqueue([t]); close(); }}>Add to queue</button>
							<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={async () => (lists = await api.playlists())}>Add to playlist…</button>
							<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { void startRadio(t); close(); }}>Start radio</button>
							{#if isTauri}<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { ui.startGroup = { trackIds: [t.id], title: t.title }; close(); }}>Start group session</button>{/if}
							<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { void share('track', t.id); close(); }}>Share</button>
							{#if !isTauri}
								<!-- Downloads need the app. -->
							{:else if downloads.byId.has(t.id)}
								<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { downloads.remove([t.id]); close(); }}>Remove download</button>
							{:else}
								<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { downloads.add([t]); close(); }}>Download</button>
							{/if}
							<a class="block px-3 py-2 hover:bg-neutral-700" href="/album/{t.album_id}">Go to album</a>
							{#if onremove}
								<button class="block w-full px-3 py-2 text-left hover:bg-neutral-700" onclick={() => { onremove(i); close(); }}>Remove from playlist</button>
							{/if}
						{/if}
					</div>
				{/if}
			</div>
		</li>
	{/each}
</ul>
