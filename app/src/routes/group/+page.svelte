<script lang="ts">
	import { goto } from '$app/navigation';
	import { fmtTime } from '$lib/api';
	import { group, REACTIONS } from '$lib/group.svelte';
	import { allow, displayQueue, presetOf, presetPermissions, queueRoom, skipMode, votesNeeded, endedText } from '$lib/groupqueue';
	import { appLink, parseInvite } from '$lib/invite';
	import { copyText } from '$lib/social';
	import { toast } from '$lib/toast.svelte';
	import { settings } from '$lib/settings.svelte';
	import type { GroupPermissions, Permission, PermissionPreset } from '$lib/types';
	import Cover from '$lib/components/Cover.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import Qr from '$lib/components/Qr.svelte';

	const st = $derived(group.st);
	const me = $derived(group.me);
	const perms = $derived(st?.permissions);
	const rows = $derived(st && perms ? displayQueue(st.queue, me, perms) : []);
	const room = $derived(st && perms ? queueRoom(st.queue, me, perms) : null);
	const skip = $derived(perms ? skipMode(me, perms) : null);
	const needed = $derived(st ? votesNeeded(st.members.length) : 1);
	const canPlay = $derived(perms ? allow(me, perms.play_pause, perms) : null);
	const np = $derived(st?.now_playing ?? null);
	const npTrack = $derived(np ? group.trackOf(np) : null);
	const pos = $derived(group.positionNow());

	const tabs = ['Queue', 'People', 'Chat', 'Host'] as const;
	let tab = $state<(typeof tabs)[number]>('Queue');
	let showQr = $state(false);
	let joinInput = $state('');
	let chatText = $state('');
	let saveName = $state('');
	let savedId = $state<number | null>(null);
	let chatEl = $state<HTMLElement>();

	$effect(() => {
		group.chatOpen = tab === 'Chat';
		if (tab === 'Chat') group.unread = 0;
		return () => (group.chatOpen = false);
	});
	$effect(() => {
		void group.chat.length;
		chatEl?.scrollTo({ top: chatEl.scrollHeight });
	});

	const shareLink = $derived(group.shareUrl || (group.code ? `mesic://join/${group.code}` : ''));
	/** The QR opens the app directly (with the server, so guests don't have to type it). */
	const qrLink = $derived(group.code ? appLink(group.code, group.shareUrl) : '');
	async function copyLink() {
		toast((await copyText(shareLink)) ? 'Invite link copied' : shareLink);
	}
	function joinByCode(e: SubmitEvent) {
		e.preventDefault();
		const inv = parseInvite(joinInput);
		if (!inv) return toast('Enter a 6-character code or an invite link', 'error');
		void goto(`/join/${inv.code}${inv.server ? `?server=${encodeURIComponent(inv.server)}` : ''}`);
	}
	function sendChat(e: SubmitEvent) {
		e.preventDefault();
		group.sendChat(chatText);
		chatText = '';
	}
	function setPerm<K extends keyof GroupPermissions>(k: K, v: GroupPermissions[K]) {
		if (perms) group.setPermissions({ ...perms, [k]: v });
	}
	const permLabels: Record<Permission, string> = { host_only: 'Host only', everyone: 'Everyone', vote: 'Vote' };
	const permRows = [
		{ k: 'add', label: 'Add songs' },
		{ k: 'skip', label: 'Skip' },
		{ k: 'reorder', label: 'Reorder and remove' },
		{ k: 'play_pause', label: 'Play, pause and seek' }
	] as const;
	const presetLabels: Record<PermissionPreset, string> = { democratic: 'Democratic', party: 'Party', host_controls: 'Host controls' };
	const modeLabel = (m: string) => (m === 'jam' ? 'Jam' : 'Listen together');
	async function save() {
		savedId = await group.saveRecap(saveName.trim() || `Group session ${group.recap?.code ?? ''}`);
	}
	function done() {
		group.dismiss();
		void goto('/');
	}
</script>

{#if !group.code}
	<h1 class="h-display mt-6 mb-5 text-4xl lg:text-5xl">Group session</h1>
	<form onsubmit={joinByCode} class="mb-6 flex gap-2">
		<label class="sr-only" for="join-code">Code or invite link</label>
		<input id="join-code" bind:value={joinInput} placeholder="Code or invite link" autocapitalize="characters" autocomplete="off" class="min-w-0 flex-1 rounded-xl bg-white px-3 py-2 font-mono tracking-widest uppercase" />
		<button class="rounded-full bg-primary px-5 font-semibold text-white transition-colors hover:bg-sea">Join</button>
	</form>
	<p class="text-sm text-muted">To start one, open the menu of a song, album or playlist and choose <b>Start group session</b>.</p>
{:else if group.ended}
	<section class="my-6 text-center">
		<h1 class="h-display text-4xl lg:text-5xl">Session over</h1>
		<p class="text-muted">{endedText(group.ended)}</p>
	</section>
	{#if group.recap}
		{@const r = group.recap}
		<div class="mb-4 grid grid-cols-3 gap-2 text-center">
			<div class="rounded-card bg-white p-3 shadow-pink"><div class="text-3xl font-black tracking-tight text-primary">{r.tracks_played.length}</div><div class="text-xs text-muted">songs played</div></div>
			<div class="rounded-card bg-white p-3 shadow-pink"><div class="text-3xl font-black tracking-tight text-primary">{r.contributors.length}</div><div class="text-xs text-muted">contributors</div></div>
			<div class="rounded-card bg-white p-3 shadow-pink"><div class="text-3xl font-black tracking-tight text-primary">{Math.max(1, Math.round((r.ended_at - r.started_at) / 60))}</div><div class="text-xs text-muted">minutes</div></div>
		</div>
		{#if r.contributors.length}
			<h2 class="mb-2 text-xl font-extrabold tracking-tight">Who added what</h2>
			<ul class="mb-4 space-y-1">
				{#each r.contributors as c, i (c.member_id)}
					<li class="flex justify-between rounded-xl bg-white px-3 py-2 text-sm"><span>{i === 0 ? '🏆 ' : ''}{c.name}</span><span class="text-muted">{c.tracks_added} song{c.tracks_added === 1 ? '' : 's'}</span></li>
				{/each}
			</ul>
		{/if}
		{#if r.tracks_played.length}
			<h2 class="mb-2 text-xl font-extrabold tracking-tight">Played</h2>
			<ol class="mb-4 space-y-1">
				{#each r.tracks_played as id, i (i)}
					{@const t = group.tracks[id]}
					<li class="flex items-center gap-3 text-sm"><Cover id={t?.cover_id} size={96} class="h-9 w-9 shrink-0" /><span class="min-w-0 truncate">{t ? `${t.title} · ${t.artist}` : `Track ${id}`}</span></li>
				{/each}
			</ol>
			{#if !group.guest}
				{#if savedId}
					<a href="/playlist/{savedId}" class="mb-4 block rounded-full bg-mist py-2 text-center font-semibold text-pink-text transition-colors hover:bg-tint">Open the playlist</a>
				{:else}
					<div class="mb-4 flex gap-2">
						<label class="sr-only" for="save-name">Playlist name</label>
						<input id="save-name" bind:value={saveName} placeholder="Group session {r.code}" class="min-w-0 flex-1 rounded-xl bg-white px-3 py-2" />
						<button onclick={save} class="rounded-full bg-primary px-4 font-semibold text-white transition-colors hover:bg-sea">Save as playlist</button>
					</div>
				{/if}
			{/if}
		{/if}
	{/if}
	<button onclick={done} class="w-full rounded-full bg-mist py-2 font-semibold text-pink-text transition-colors hover:bg-tint">Done</button>
{:else if st}
	<div class="mt-6 mb-5 flex items-start justify-between gap-3">
		<div>
			<div class="text-xs font-bold tracking-[0.16em] text-pink-text uppercase">{modeLabel(st.mode)}{st.locked ? ' · locked' : ''}</div>
			<h1 class="font-mono text-3xl font-black tracking-[0.3em] text-primary" aria-label="Session code {st.code.split('').join(' ')}">{st.code}</h1>
			<div class="text-xs text-muted">{st.members.length}/5 people</div>
		</div>
		<div class="flex gap-1">
			<button onclick={copyLink} class="flex items-center gap-1 rounded-full bg-mist px-3 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint"><Icon name="share" size={16} />Invite</button>
			<button onclick={() => (showQr = !showQr)} aria-pressed={showQr} class="rounded-full bg-mist px-3 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">QR</button>
		</div>
	</div>
	{#if showQr}
		<div class="mb-4 flex flex-col items-center gap-2 rounded-card bg-white p-4 shadow-pink">
			<Qr text={qrLink} />
			<p class="text-center text-xs break-all text-muted">{shareLink}</p>
		</div>
	{/if}

	<section class="relative mb-4 overflow-hidden rounded-card bg-white p-4 shadow-pink" aria-label="Now playing">
		{#each group.floating as f (f.id)}
			<span class="float pointer-events-none absolute bottom-2 text-3xl" style="left: {f.x}%" aria-hidden="true">{f.emoji}</span>
		{/each}
		{#if np && npTrack}
			<div class="flex items-center gap-3">
				<Cover id={npTrack.cover_id} size={300} class="h-20 w-20 shrink-0" />
				<div class="min-w-0 flex-1">
					<div class="truncate font-semibold">{npTrack.title}</div>
					<div class="truncate text-sm text-muted">{npTrack.artist}</div>
					<div class="truncate text-xs text-muted">added by {np.added_by_name}</div>
				</div>
			</div>
			<div class="mt-3 h-1 rounded-full bg-mist"><div class="h-1 rounded-full bg-primary" style="width: {np.duration_ms ? Math.min(100, (pos / np.duration_ms) * 100) : 0}%"></div></div>
			<div class="mt-1 flex justify-between text-xs text-muted"><span>{fmtTime(pos)}</span><span>{fmtTime(np.duration_ms)}</span></div>
		{:else}
			<p class="py-4 text-center text-muted">Nothing playing. Add a song to get started.</p>
		{/if}
		<div class="mt-3 flex items-center justify-center gap-3">
			<button onclick={() => group.togglePlay()} disabled={!canPlay} aria-label={st.state === 'playing' ? 'Pause' : 'Play'} class="rounded-full bg-primary p-3 text-white disabled:opacity-40 transition-colors hover:bg-sea">
				<Icon name={st.state === 'playing' ? 'pause' : 'play'} size={28} />
			</button>
			{#if skip}
				<button onclick={() => group.skip()} class="flex items-center gap-1 rounded-full bg-mist px-4 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">
					<Icon name="next" size={18} />{skip === 'vote' ? `Vote to skip ${st.skip_votes}/${needed}` : 'Skip'}
				</button>
			{/if}
		</div>
		{#if canPlay === 'vote'}<p class="mt-2 text-center text-xs text-muted">Play and pause go to a vote</p>{/if}
		{#if group.vote}<p class="mt-2 text-center text-xs text-pink-text" role="status">Vote: {group.vote.action.split(':')[0]} · {group.vote.votes}/{group.vote.needed}</p>{/if}
		<div class="mt-3 flex justify-center gap-1" role="group" aria-label="Reactions">
			{#each REACTIONS as e (e)}
				<button onclick={() => group.act({ type: 'group_react', emoji: e })} class="rounded-full p-2 text-xl hover:bg-mist" aria-label="React {e}">{e}</button>
			{/each}
		</div>
		<p class="mt-2 text-center text-xs text-muted">
			{#if group.audible}
				{st.mode === 'jam' ? 'Playing out loud on this device' : `Playing in sync on this device${group.drift !== null ? ` · ${Math.abs(group.drift)} ms off` : ''}${settings.latencyMs ? ` · latency ${settings.latencyMs} ms` : ''}`}
			{:else if group.localPaused}
				Sleep timer stopped the music on this device; the session goes on · Play rejoins
			{:else}
				Playing on {st.members.find((m) => m.is_host)?.name ?? 'the host'}'s device
			{/if}
		</p>
	</section>

	<div class="mb-3 flex gap-2" role="tablist">
		{#each tabs as t (t)}
			{#if t !== 'Host' || group.isHost}
				<button role="tab" aria-selected={tab === t} onclick={() => (tab = t)} class="relative rounded-full px-3 py-1 text-sm font-semibold transition-colors {tab === t ? 'bg-primary text-white shadow-pink' : 'bg-mist text-pink-text hover:bg-tint'}">
					{t}{#if t === 'Chat' && group.unread}<span class="ml-1 rounded-full bg-primary px-1.5 text-[10px] font-bold text-white">{group.unread}</span>{/if}
				</button>
			{/if}
		{/each}
	</div>

	{#if tab === 'Queue'}
		<div class="mb-2 flex items-center justify-between text-sm">
			<a href="/search" class="text-pink-text">+ Add songs</a>
			{#if room !== null}<span class="text-xs text-muted">You can add {room} more</span>{/if}
		</div>
		<ol>
			{#each rows as r, i (r.item.item_id)}
				{@const t = group.trackOf(r.item)}
				{#if r.newRound}<li class="mt-2 mb-1 text-[10px] tracking-widest text-muted uppercase" aria-hidden="true">Round {r.round}</li>{/if}
				<li class="flex items-center gap-2 py-1.5">
					<Cover id={t.cover_id} size={96} class="h-10 w-10 shrink-0" />
					<div class="min-w-0 flex-1">
						<div class="truncate text-sm">{t.title}</div>
						<div class="truncate text-xs text-muted">{t.artist}{t.artist ? ' · ' : ''}<span class={r.mine ? 'text-pink-text' : ''}>{r.autoplay ? 'Autoplay' : r.mine ? 'added by you' : `added by ${r.item.added_by_name}`}</span></div>
					</div>
					<button onclick={() => group.act({ type: 'group_upvote', item_id: r.item.item_id })} aria-label="Upvote {t.title} ({r.item.votes} votes)" class="flex items-center rounded-full px-2 py-1 text-xs {r.item.votes ? 'bg-tint text-sea' : 'text-muted'}">
						<Icon name="up" size={18} />{r.item.votes || ''}
					</button>
					{#if r.move}
						<button disabled={i === 0} onclick={() => group.act({ type: 'group_move', item_id: r.item.item_id, to_index: i - 1 })} aria-label="Move {t.title} up{r.move === 'vote' ? ' (vote)' : ''}" class="p-1 text-muted disabled:opacity-30">↑</button>
						<button disabled={i === rows.length - 1} onclick={() => group.act({ type: 'group_move', item_id: r.item.item_id, to_index: i + 1 })} aria-label="Move {t.title} down{r.move === 'vote' ? ' (vote)' : ''}" class="p-1 text-muted disabled:opacity-30">↓</button>
					{/if}
					{#if r.remove}
						<button onclick={() => group.act({ type: 'group_remove', item_id: r.item.item_id })} aria-label="Remove {t.title}{r.remove === 'vote' ? ' (vote)' : ''}" class="p-1 text-muted"><Icon name="close" size={18} /></button>
					{/if}
				</li>
			{:else}
				<li class="py-4 text-center text-sm text-muted">The queue is empty. When it runs out, autoplay picks songs everyone likes.</li>
			{/each}
		</ol>
	{:else if tab === 'People'}
		<ul class="space-y-1">
			{#each st.members as m (m.id)}
				<li class="flex items-center gap-3 rounded-xl bg-white px-3 py-2">
					<span class="h-2 w-2 shrink-0 rounded-full {m.connected ? 'bg-primary' : 'bg-muted/40'}" title={m.connected ? 'Connected' : 'Reconnecting'}></span>
					<span class="min-w-0 flex-1 truncate">{m.name}{m.id === group.memberId ? ' (you)' : ''}</span>
					{#if m.is_host}<span class="rounded-xl bg-primary px-1.5 text-[10px] font-bold text-white uppercase">Host</span>{/if}
					{#if m.is_guest}<span class="rounded-xl bg-tint px-1.5 text-[10px] uppercase">Guest</span>{/if}
					{#if !m.connected}<span class="text-xs text-muted">away</span>{/if}
					{#if group.isHost && m.id !== group.memberId}
						{#if !m.is_guest}<button onclick={() => confirm(`Make ${m.name} the host?`) && group.act({ type: 'group_pass_host', member_id: m.id })} class="text-xs text-muted">Make host</button>{/if}
						<button onclick={() => confirm(`Remove ${m.name}? They can't rejoin.`) && group.act({ type: 'group_kick', member_id: m.id })} class="text-xs text-bad">Remove</button>
					{/if}
				</li>
			{/each}
		</ul>
	{:else if tab === 'Chat'}
		<div bind:this={chatEl} class="mb-2 max-h-80 space-y-2 overflow-y-auto" aria-live="polite">
			{#each group.chat as c (c.id)}
				<div class="flex {c.mine ? 'justify-end' : ''}">
					<div class="max-w-[80%] rounded-[28px] px-3 py-1.5 text-sm {c.mine ? 'bg-primary text-white' : 'bg-mist'}">
						{#if !c.mine}<div class="text-[11px] font-semibold text-muted">{c.name}</div>{/if}
						<div class="break-words whitespace-pre-wrap">{c.text}</div>
					</div>
				</div>
			{:else}
				<p class="py-4 text-center text-sm text-muted">Say hi 👋</p>
			{/each}
		</div>
		<form onsubmit={sendChat} class="flex gap-2">
			<label class="sr-only" for="chat-input">Message</label>
			<input id="chat-input" bind:value={chatText} maxlength="500" placeholder="Message" class="min-w-0 flex-1 rounded-full bg-white px-4 py-2" />
			<button disabled={!chatText.trim()} class="rounded-full bg-primary px-4 font-semibold text-white disabled:opacity-40 transition-colors hover:bg-sea">Send</button>
		</form>
	{:else if tab === 'Host' && group.isHost && perms}
		<section class="space-y-3">
			<label class="flex items-center justify-between">Preset
				<select value={presetOf(perms) ?? ''} onchange={(e) => e.currentTarget.value && group.setPermissions(presetPermissions(e.currentTarget.value as PermissionPreset))} class="rounded-xl bg-white px-2 py-1">
					{#if !presetOf(perms)}<option value="">Custom</option>{/if}
					{#each Object.entries(presetLabels) as [v, l] (v)}<option value={v}>{l}</option>{/each}
				</select>
			</label>
			{#each permRows as p (p.k)}
				<label class="flex items-center justify-between text-sm">{p.label}
					<select value={perms[p.k]} onchange={(e) => setPerm(p.k, e.currentTarget.value as Permission)} class="rounded-xl bg-white px-2 py-1">
						{#each Object.entries(permLabels) as [v, l] (v)}<option value={v}>{l}</option>{/each}
					</select>
				</label>
			{/each}
			<label class="flex items-center justify-between text-sm">Songs per person in the queue
				<select value={perms.max_queued_per_member} onchange={(e) => setPerm('max_queued_per_member', Number(e.currentTarget.value))} class="rounded-xl bg-white px-2 py-1">
					{#each [0, 3, 5, 10, 20, 50] as n (n)}<option value={n}>{n || 'No limit'}</option>{/each}
				</select>
			</label>
			<label class="flex items-center justify-between text-sm">Fair queue (take turns)
				<input type="checkbox" checked={perms.fair_queue} onchange={(e) => setPerm('fair_queue', e.currentTarget.checked)} class="h-5 w-5 accent-primary" />
			</label>
			<label class="flex items-center justify-between text-sm">Guests can control playback
				<input type="checkbox" checked={perms.guests_can_control} onchange={(e) => setPerm('guests_can_control', e.currentTarget.checked)} class="h-5 w-5 accent-primary" />
			</label>
			<label class="flex items-center justify-between text-sm"><span class="flex items-center gap-1"><Icon name="lock" size={16} />Lock session (no new people)</span>
				<input type="checkbox" checked={st.locked} onchange={(e) => group.act({ type: 'group_lock', locked: e.currentTarget.checked })} class="h-5 w-5 accent-primary" />
			</label>
			<button onclick={() => confirm('End the session for everyone?') && group.act({ type: 'group_end' })} class="w-full rounded-full bg-bad-soft py-2 font-semibold text-bad">End session for everyone</button>
		</section>
	{/if}

	<button onclick={() => confirm('Leave this session?') && group.leave()} class="mt-6 w-full rounded-full bg-mist py-2 font-semibold text-pink-text transition-colors hover:bg-tint">Leave session</button>
{:else}
	<p class="mt-8 text-center text-muted">Connecting to {group.code}…</p>
{/if}

<style>
	.float {
		animation: float-up 2.6s ease-out forwards;
	}
	@keyframes float-up {
		from { transform: translateY(0) scale(0.8); opacity: 1; }
		to { transform: translateY(-160px) scale(1.4); opacity: 0; }
	}
	@media (prefers-reduced-motion: reduce) {
		.float { animation: none; opacity: 0.8; }
	}
</style>
