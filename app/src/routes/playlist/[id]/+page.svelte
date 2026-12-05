<script lang="ts">
	import { page } from '$app/state';
	import { api, fmtTime } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import { smartShuffle } from '$lib/discovery';
	import { share, updatePlaylist } from '$lib/social';
	import { forgetImage } from '$lib/rest';
	import { load, save } from '$lib/store';
	import { toast, toastError } from '$lib/toast.svelte';
	import { ui } from '$lib/ui.svelte';
	import type { Playlist, ShuffleItem, Track } from '$lib/types';
	import { isTauri } from '$lib/platform';
	import PlaylistCover from '$lib/components/PlaylistCover.svelte';
	import TrackList from '$lib/components/TrackList.svelte';
	import DownloadButton from '$lib/components/DownloadButton.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Collaborators from '$lib/components/Collaborators.svelte';
	import SmartRulesEditor from '$lib/components/SmartRulesEditor.svelte';

	const id = $derived(Number(page.params.id));
	let reload = $state(0);
	let me = $state<number | null>(null);
	let panel = $state<'none' | 'rules' | 'people'>('none');
	/** Smart shuffle on/off per playlist (this device). */
	let smartOn = $state(false);
	let shuffled = $state<ShuffleItem[] | null>(null);
	let shuffling = $state(false);

	$effect(() => {
		api.session().then((s) => (me = s?.user.id ?? null));
	});
	$effect(() => {
		smartOn = !!load<Record<string, boolean>>('mesic.smartShuffle', {})[id];
		shuffled = null;
	});
	const remove = (position: number) => api.playlistRemove(id, [position]).then(() => reload++);

	function setSmart(on: boolean) {
		smartOn = on;
		save('mesic.smartShuffle', { ...load<Record<string, boolean>>('mesic.smartShuffle', {}), [id]: on });
		shuffled = null;
	}
	async function reshuffle() {
		shuffling = true;
		try {
			shuffled = await smartShuffle(id);
			if (!shuffled) {
				smartOn = false;
				toast('Smart shuffle isn’t available on this server');
			}
		} catch (e) {
			smartOn = false;
			toastError(e);
		} finally {
			shuffling = false;
		}
	}
	$effect(() => {
		if (smartOn && !shuffled && !shuffling) void reshuffle();
	});

	async function saveRules(p: Playlist, rules: Record<string, unknown>) {
		try {
			await updatePlaylist(p.id, { smart_rules: rules });
			panel = 'none';
			forgetImage(`playlists/${p.id}/cover`);
			reload++;
		} catch (e) {
			toastError(e);
		}
	}
	function playShuffle(tracks: Track[]) {
		if (smartOn && shuffled) return playback.playTracks(shuffled, 0);
		return playback.playTracks(tracks, Math.floor(Math.random() * tracks.length), true);
	}
</script>

{#key reload}
	{#await api.playlist(id) then { playlist, tracks }}
		{@const owner = me !== null && playlist.owner_id === me}
		{@const smart = !!playlist.smart_rules}
		{@const list = smartOn && shuffled ? shuffled : tracks}
		<div class="mt-6 mb-8 flex flex-col items-center gap-6 text-center md:flex-row md:items-end md:text-left">
			<PlaylistCover {playlist} class="aspect-square w-56 shrink-0 rounded-[28px] shadow-pink-lg md:w-64" bust={reload} />
			<div class="flex min-w-0 flex-col items-center gap-2 md:items-start">
				<p class="text-xs font-bold tracking-[0.16em] text-pink-text uppercase">Playlist</p>
				<h1 class="h-display text-4xl lg:text-5xl">{playlist.name}</h1>
				<p class="text-xs text-muted">
					{smart ? 'Smart playlist · ' : ''}{playlist.collaborative ? 'Collaborative · ' : ''}{playlist.owner} · {playlist.track_count} songs · {fmtTime(playlist.duration_ms)}
				</p>
				<div class="flex flex-wrap justify-center gap-2 md:justify-start">
					<button onclick={() => playback.playTracks(list)} class="rounded-full bg-primary px-7 py-2.5 font-bold shadow-pink text-white transition-colors hover:bg-sea">Play</button>
					<button onclick={() => playShuffle(tracks)} class="rounded-full bg-mist px-7 py-2.5 font-bold text-pink-text transition-colors hover:bg-tint">Shuffle</button>
					{#if isTauri}<DownloadButton {tracks} />{/if}
				</div>
				<div class="flex flex-wrap justify-center gap-2 md:justify-start text-sm">
					<button onclick={() => setSmart(!smartOn)} aria-pressed={smartOn} class="flex items-center gap-1 rounded-full px-3 py-1.5 font-semibold transition-colors {smartOn ? 'bg-tint text-sea ring-2 ring-primary' : 'bg-mist text-pink-text hover:bg-tint'}">
						<Icon name="shuffle" size={16} />Smart shuffle
					</button>
					{#if isTauri}<button onclick={() => (ui.startGroup = { trackIds: list.map((t) => t.id), title: playlist.name })} class="flex items-center gap-1 rounded-full bg-mist px-3 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="group" size={16} />Group session</button>{/if}
					<button onclick={() => share('playlist', playlist.id)} class="flex items-center gap-1 rounded-full bg-mist px-3 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="share" size={16} />Share</button>
					{#if owner && smart}<button onclick={() => (panel = panel === 'rules' ? 'none' : 'rules')} aria-expanded={panel === 'rules'} class="rounded-full bg-mist px-3 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint">Edit rules</button>{/if}
					{#if owner && !smart}<button onclick={() => (panel = panel === 'people' ? 'none' : 'people')} aria-expanded={panel === 'people'} class="rounded-full bg-mist px-3 py-1.5 font-semibold text-pink-text transition-colors hover:bg-tint">Collaborators</button>{/if}
				</div>
			</div>
		</div>
		{#if panel === 'rules'}
			<div class="mb-4"><SmartRulesEditor rules={playlist.smart_rules} onsave={(r) => saveRules(playlist, r)} oncancel={() => (panel = 'none')} /></div>
		{:else if panel === 'people'}
			<div class="mb-4"><Collaborators {playlist} onchange={() => reload++} /></div>
		{/if}
		{#if smartOn}
			<p class="mb-2 flex items-center justify-between text-xs text-muted">
				<span>{shuffling ? 'Shuffling…' : 'Smart shuffle mixes in recommendations, marked REC.'}</span>
				<button onclick={reshuffle} disabled={shuffling} class="text-pink-text">Reshuffle</button>
			</p>
		{/if}
		{#if smartOn && shuffled}
			<TrackList tracks={shuffled} recommended={shuffled.map((t) => t.recommended)} />
		{:else}
			<TrackList {tracks} onremove={smart ? undefined : remove} />
		{/if}
	{:catch e}
		<p class="mt-4 text-bad" role="alert">{e}</p>
	{/await}
{/key}
