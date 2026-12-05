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
	import { ask } from '$lib/confirm.svelte';
	import { tintFor } from '$lib/friends';
	import { isTauri } from '$lib/platform';
	import { ui } from '$lib/ui.svelte';
	import { tabKey } from '$lib/tabs';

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
	const shownTabs = $derived(tabs.filter((t) => t !== 'Host' || group.isHost));
	$effect(() => {
		if (!shownTabs.includes(tab)) tab = 'Queue'; // host passed on while on the Host tab
	});
	const tabId = (t: string) => `gtab-${t.toLowerCase()}`;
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
	async function makeHost(m: { id: string; name: string }) {
		if (await ask({ title: `Make ${m.name} the host?`, message: 'They get the host controls for this session.', confirm: 'Make host' })) group.act({ type: 'group_pass_host', member_id: m.id });
	}
	async function kick(m: { id: string; name: string }) {
		if (await ask({ title: `Remove ${m.name}?`, message: "They can't rejoin this session.", confirm: 'Remove', danger: true })) group.act({ type: 'group_kick', member_id: m.id });
	}
	async function end() {
		if (await ask({ title: 'End the session for everyone?', message: 'Playback stops for everyone and the session closes.', confirm: 'End session', danger: true })) group.act({ type: 'group_end' });
	}
	async function leave() {
		if (await ask({ title: 'Leave this session?', confirm: 'Leave' })) group.leave();
	}
	const people = (n: number) => `${n} ${n === 1 ? 'person' : 'people'}`;
	function done() {
		group.dismiss();
		void goto('/');
	}
</script>

{#snippet header(s: NonNullable<typeof st>)}
	<section class="rounded-card bg-white p-5 shadow-pink" aria-label="Session">
		<div class="flex flex-wrap items-start justify-between gap-3">
			<div class="min-w-0">
				<div class="eyebrow flex items-center gap-1">{modeLabel(s.mode)}{#if s.locked}<span class="flex items-center gap-0.5"> · <Icon name="lock" size={12} />locked</span>{/if}</div>
				<h1 class="mt-1 font-mono text-4xl font-black tracking-[0.3em] text-primary" aria-label="Session code {s.code.split('').join(' ')}">{s.code}</h1>
				<div class="mt-2 flex items-center gap-2">
					<div class="flex -space-x-2" aria-hidden="true">
						{#each s.members.slice(0, 5) as m (m.id)}<span class="grid h-7 w-7 place-items-center rounded-full border-2 border-white text-[11px] font-black uppercase {tintFor(m.name)}">{m.name.slice(0, 1)}</span>{/each}
					</div>
					<span class="text-sm font-semibold text-muted">{people(s.members.length)}</span>
				</div>
			</div>
			<div class="flex gap-1.5">
				<button onclick={copyLink} class="pill pill-primary px-4 py-2 text-sm shadow-pink"><Icon name="share" size={16} />Invite</button>
				<button onclick={() => (showQr = !showQr)} aria-pressed={showQr} class="pill px-4 py-2 text-sm {showQr ? 'bg-tint text-sea' : 'pill-ghost'}">QR</button>
			</div>
		</div>
		{#if showQr}
			<div class="mt-4 flex flex-col items-center gap-2 rounded-2xl bg-frost p-4">
				<div class="rounded-2xl bg-white p-3"><Qr text={qrLink} /></div>
				<p class="text-center text-xs break-all text-muted">{shareLink}</p>
			</div>
		{/if}
	</section>
{/snippet}

{#snippet nowPlaying(s: NonNullable<typeof st>)}
	<section class="relative overflow-hidden rounded-card bg-white p-5 shadow-pink" aria-label="Now playing">
		{#each group.floating as f (f.id)}
			<span class="float pointer-events-none absolute bottom-2 text-3xl" style="left: {f.x}%" aria-hidden="true">{f.emoji}</span>
		{/each}
		{#if np && npTrack}
			<div class="flex items-center gap-4 {ui.wide ? 'flex-col text-center' : ''}">
				<Cover id={npTrack.cover_id} size={300} class="{ui.wide ? 'aspect-square w-full max-w-[16rem] rounded-[24px]' : 'h-24 w-24'} shrink-0 shadow-pink-lg" />
				<div class="min-w-0 flex-1 {ui.wide ? 'w-full' : ''}">
					<div class="truncate text-lg font-extrabold tracking-tight">{npTrack.title}</div>
					<div class="truncate text-sm font-semibold text-pink-text">{npTrack.artist}</div>
					<div class="truncate text-xs text-muted">added by {np.added_by_name}</div>
				</div>
			</div>
			<div class="mt-4 h-1.5 rounded-full bg-mist"><div class="h-1.5 rounded-full bg-primary" style="width: {np.duration_ms ? Math.min(100, (pos / np.duration_ms) * 100) : 0}%"></div></div>
			<div class="mt-1 flex justify-between text-xs font-semibold text-muted tabular-nums"><span>{fmtTime(pos)}</span><span>{fmtTime(np.duration_ms)}</span></div>
		{:else}
			<div class="py-6 text-center">
				<span class="mx-auto grid h-14 w-14 place-items-center rounded-full bg-tint text-sea"><Icon name="queue" size={26} /></span>
				<p class="mt-3 font-bold">Nothing playing</p>
				<p class="text-sm text-muted">Add a song to get started.</p>
			</div>
		{/if}
		<div class="mt-3 flex items-center justify-center gap-3">
			<button onclick={() => group.togglePlay()} disabled={!canPlay} aria-label={s.state === 'playing' ? 'Pause' : 'Play'} class="grid h-14 w-14 place-items-center rounded-full bg-primary text-white shadow-pink transition-colors hover:bg-sea disabled:opacity-40">
				<Icon name={s.state === 'playing' ? 'pause' : 'play'} size={30} />
			</button>
			{#if skip}
				<button onclick={() => group.skip()} class="pill pill-ghost px-4 py-2.5 text-sm">
					<Icon name="next" size={18} />{skip === 'vote' ? `Vote to skip ${s.skip_votes}/${needed}` : 'Skip'}
				</button>
			{/if}
		</div>
		{#if canPlay === 'vote'}<p class="mt-2 text-center text-xs text-muted">Play and pause go to a vote</p>{/if}
		{#if group.vote}<p class="mt-2 text-center text-xs font-semibold text-pink-text" role="status">Vote: {group.vote.action.split(':')[0]} · {group.vote.votes}/{group.vote.needed}</p>{/if}
		<div class="mt-3 flex flex-wrap justify-center gap-1 rounded-full bg-frost p-1" role="group" aria-label="Reactions">
			{#each REACTIONS as e (e)}
				<button onclick={() => group.act({ type: 'group_react', emoji: e })} class="rounded-full p-2 text-xl transition-transform hover:bg-white active:scale-90" aria-label="React {e}">{e}</button>
			{/each}
		</div>
		<p class="mt-3 text-center text-xs text-muted">
			{#if group.audible}
				{s.mode === 'jam' ? 'Playing out loud on this device' : `Playing in sync on this device${group.drift !== null ? ` · ${Math.abs(group.drift)} ms off` : ''}${settings.latencyMs ? ` · latency ${settings.latencyMs} ms` : ''}`}
			{:else if group.localPaused}
				Sleep timer stopped the music on this device; the session goes on · Play rejoins
			{:else}
				Playing on {s.members.find((m) => m.is_host)?.name ?? 'the host'}'s device
			{/if}
		</p>
	</section>
{/snippet}

{#snippet panel(s: NonNullable<typeof st>)}
	<div class="sticky top-0 z-10 -mx-1 mb-3 bg-frost/90 px-1 py-2 backdrop-blur {ui.wide ? 'rounded-t-card' : ''}">
		<div class="flex gap-1 rounded-full bg-white p-1 shadow-pink" role="tablist" aria-label="Session">
			{#each shownTabs as t (t)}
				{#if t !== 'Host' || group.isHost}
					<button role="tab" id={tabId(t)} aria-controls="gpanel" aria-selected={tab === t} tabindex={tab === t ? 0 : -1} onclick={() => (tab = t)} onkeydown={(e) => tabKey(e, shownTabs, tab, (x) => (tab = x), tabId)} class="relative flex-1 rounded-full px-3 py-1.5 text-sm font-bold transition-colors {tab === t ? 'bg-primary text-white shadow-pink' : 'text-pink-text hover:bg-mist'}">
						{t}{#if t === 'Chat' && group.unread}<span class="ml-1 rounded-full {tab === t ? 'bg-white text-primary' : 'bg-primary text-white'} px-1.5 text-[10px] font-bold">{group.unread}</span>{/if}
					</button>
				{/if}
			{/each}
		</div>
	</div>

	<div role="tabpanel" id="gpanel" aria-labelledby={tabId(tab)} tabindex="-1" class="outline-none">
	{#if tab === 'Queue'}
		<div class="mb-2 flex items-center justify-between gap-2 text-sm">
			<a href="/search" class="pill pill-ghost px-3 py-1.5">+ Add songs</a>
			{#if room !== null}<span class="text-xs font-semibold text-muted">You can add {room} more</span>{/if}
		</div>
		<ol class="list-card overflow-hidden">
			{#each rows as r, i (r.item.item_id)}
				{@const t = group.trackOf(r.item)}
				{#if r.newRound}<li class="bg-frost px-3 pt-2 pb-1 text-[10px] font-bold tracking-widest text-muted uppercase" aria-hidden="true">Round {r.round}</li>{/if}
				<li class="flex items-center gap-2 px-3 py-2">
					<Cover id={t.cover_id} size={96} class="h-11 w-11 shrink-0" />
					<div class="min-w-0 flex-1">
						<div class="truncate text-sm font-semibold">{t.title}</div>
						<div class="truncate text-xs text-muted">{t.artist}{t.artist ? ' · ' : ''}<span class={r.mine ? 'text-pink-text' : ''}>{r.autoplay ? 'Autoplay' : r.mine ? 'added by you' : `added by ${r.item.added_by_name}`}</span></div>
					</div>
					<button onclick={() => group.act({ type: 'group_upvote', item_id: r.item.item_id })} aria-label="Upvote {t.title} ({r.item.votes} votes)" class="flex items-center rounded-full px-2 py-1 text-xs font-bold transition-colors {r.item.votes ? 'bg-tint text-sea' : 'text-muted hover:bg-mist'}">
						<Icon name="up" size={18} />{r.item.votes || ''}
					</button>
					{#if r.move}
						<button disabled={i === 0} onclick={() => group.act({ type: 'group_move', item_id: r.item.item_id, to_index: i - 1 })} aria-label="Move {t.title} up{r.move === 'vote' ? ' (vote)' : ''}" class="rounded-full p-1 text-muted hover:bg-mist disabled:opacity-30">↑</button>
						<button disabled={i === rows.length - 1} onclick={() => group.act({ type: 'group_move', item_id: r.item.item_id, to_index: i + 1 })} aria-label="Move {t.title} down{r.move === 'vote' ? ' (vote)' : ''}" class="rounded-full p-1 text-muted hover:bg-mist disabled:opacity-30">↓</button>
					{/if}
					{#if r.remove}
						<button onclick={() => group.act({ type: 'group_remove', item_id: r.item.item_id })} aria-label="Remove {t.title}{r.remove === 'vote' ? ' (vote)' : ''}" class="rounded-full p-1 text-muted hover:bg-mist hover:text-sea"><Icon name="close" size={18} /></button>
					{/if}
				</li>
			{:else}
				<li class="px-6 py-10 text-center">
					<span class="mx-auto grid h-14 w-14 place-items-center rounded-full bg-tint text-sea"><Icon name="queue" size={26} /></span>
					<p class="mt-3 font-bold">The queue is empty</p>
					<p class="mx-auto mt-1 max-w-xs text-sm text-muted">Add songs from Search. When it runs out, autoplay picks songs everyone likes.</p>
				</li>
			{/each}
		</ol>
	{:else if tab === 'People'}
		<ul class="list-card overflow-hidden">
			{#each s.members as m (m.id)}
				<li class="flex items-center gap-3 px-3 py-2.5">
					<span class="relative grid h-9 w-9 shrink-0 place-items-center rounded-full text-sm font-black uppercase {tintFor(m.name)}" aria-hidden="true">{m.name.slice(0, 1)}
						<span class="absolute -right-0.5 -bottom-0.5 h-3 w-3 rounded-full border-2 border-white {m.connected ? 'bg-ok-dot' : 'bg-muted/40'}"></span>
					</span>
					<span class="min-w-0 flex-1 truncate font-semibold" title={m.connected ? 'Connected' : 'Reconnecting'}>{m.name}{m.id === group.memberId ? ' (you)' : ''}</span>
					{#if m.is_host}<span class="rounded-full bg-primary px-2 py-0.5 text-[10px] font-bold text-white uppercase">Host</span>{/if}
					{#if m.is_guest}<span class="rounded-full bg-tint px-2 py-0.5 text-[10px] font-bold text-sea uppercase">Guest</span>{/if}
					{#if !m.connected}<span class="text-xs text-muted">away</span>{/if}
					{#if group.isHost && m.id !== group.memberId}
						{#if !m.is_guest}<button onclick={() => makeHost(m)} class="rounded-full px-2.5 py-1 text-xs font-bold text-pink-text hover:bg-mist">Make host</button>{/if}
						<button onclick={() => kick(m)} class="rounded-full px-2.5 py-1 text-xs font-bold text-bad hover:bg-bad-soft">Remove</button>
					{/if}
				</li>
			{/each}
		</ul>
	{:else if tab === 'Chat'}
		<div class="rounded-card bg-white p-3 shadow-pink">
			<div bind:this={chatEl} class="mb-3 max-h-96 min-h-48 space-y-2 overflow-y-auto" aria-live="polite">
				{#each group.chat as c (c.id)}
					<div class="flex {c.mine ? 'justify-end' : ''}">
						<div class="max-w-[80%] rounded-[22px] px-3 py-1.5 text-sm {c.mine ? 'bg-primary text-white' : 'bg-mist'}">
							{#if !c.mine}<div class="text-[11px] font-bold text-pink-text">{c.name}</div>{/if}
							<div class="break-words whitespace-pre-wrap">{c.text}</div>
						</div>
					</div>
				{:else}
					<div class="py-10 text-center">
						<span class="mx-auto grid h-14 w-14 place-items-center rounded-full bg-tint text-sea"><Icon name="chat" size={24} /></span>
						<p class="mt-3 font-bold">No messages yet</p>
						<p class="text-sm text-muted">Say hi 👋</p>
					</div>
				{/each}
			</div>
			<form onsubmit={sendChat} class="flex gap-2">
				<label class="sr-only" for="chat-input">Message</label>
				<input id="chat-input" bind:value={chatText} maxlength="500" placeholder="Message" class="min-w-0 flex-1 rounded-full bg-white px-4 py-2" />
				<button disabled={!chatText.trim()} class="pill pill-primary px-5 disabled:opacity-40">Send</button>
			</form>
		</div>
	{:else if tab === 'Host' && group.isHost && perms}
		<div class="list-card">
			<label class="flex items-center justify-between gap-3 px-4 py-3 font-semibold">Preset
				<select value={presetOf(perms) ?? ''} onchange={(e) => e.currentTarget.value && group.setPermissions(presetPermissions(e.currentTarget.value as PermissionPreset))} class="rounded-full bg-white px-3 py-1.5 font-semibold">
					{#if !presetOf(perms)}<option value="">Custom</option>{/if}
					{#each Object.entries(presetLabels) as [v, l] (v)}<option value={v}>{l}</option>{/each}
				</select>
			</label>
			{#each permRows as p (p.k)}
				<label class="flex items-center justify-between gap-3 px-4 py-3 text-sm">{p.label}
					<select value={perms[p.k]} onchange={(e) => setPerm(p.k, e.currentTarget.value as Permission)} class="rounded-full bg-white px-3 py-1.5">
						{#each Object.entries(permLabels) as [v, l] (v)}<option value={v}>{l}</option>{/each}
					</select>
				</label>
			{/each}
			<label class="flex items-center justify-between gap-3 px-4 py-3 text-sm">Songs per person in the queue
				<select value={perms.max_queued_per_member} onchange={(e) => setPerm('max_queued_per_member', Number(e.currentTarget.value))} class="rounded-full bg-white px-3 py-1.5">
					{#each [0, 3, 5, 10, 20, 50] as n (n)}<option value={n}>{n || 'No limit'}</option>{/each}
				</select>
			</label>
			<label class="flex items-center justify-between gap-3 px-4 py-3 text-sm">Fair queue (take turns)
				<input type="checkbox" role="switch" class="switch" checked={perms.fair_queue} onchange={(e) => setPerm('fair_queue', e.currentTarget.checked)} />
			</label>
			<label class="flex items-center justify-between gap-3 px-4 py-3 text-sm">Guests can control playback
				<input type="checkbox" role="switch" class="switch" checked={perms.guests_can_control} onchange={(e) => setPerm('guests_can_control', e.currentTarget.checked)} />
			</label>
			<label class="flex items-center justify-between gap-3 px-4 py-3 text-sm"><span class="flex items-center gap-1"><Icon name="lock" size={16} />Lock session (no new people)</span>
				<input type="checkbox" role="switch" class="switch" checked={s.locked} onchange={(e) => group.act({ type: 'group_lock', locked: e.currentTarget.checked })} />
			</label>
			<div class="p-4"><button onclick={end} class="pill w-full bg-bad-soft py-2.5 text-bad hover:bg-bad hover:text-white">End session for everyone</button></div>
		</div>
	{/if}
	</div>
{/snippet}

{#if !group.code}
	<h1 class="h-display mt-6 mb-5 text-4xl lg:text-5xl">Group session</h1>
	<section class="relative overflow-hidden rounded-[28px] bg-gradient-to-br from-tint via-mist to-peach-2 p-6 shadow-pink sm:p-8">
		<span class="pointer-events-none absolute -top-16 -right-16 h-56 w-56 rounded-full border-[14px] border-white/60" aria-hidden="true"></span>
		<div class="relative max-w-xl">
			<span class="grid h-14 w-14 place-items-center rounded-2xl bg-primary text-white shadow-pink"><Icon name="group" size={30} /></span>
			{#if isTauri}
				<h2 class="mt-4 text-3xl font-black tracking-[-0.03em] text-ink sm:text-4xl">Start or join a session</h2>
				<p class="mt-2 text-ink/80"><b>Jam</b>: one device plays out loud while everyone adds songs from their phone. <b>Listen together</b>: everyone hears the same song on their own device, in sync.</p>
				<form onsubmit={joinByCode} class="mt-5 flex gap-2">
					<label class="sr-only" for="join-code">Code or invite link</label>
					<input id="join-code" bind:value={joinInput} placeholder="Code or invite link" autocapitalize="characters" autocomplete="off" class="min-w-0 flex-1 rounded-full bg-white px-4 py-3 font-mono tracking-widest uppercase" />
					<button class="pill pill-primary px-6 shadow-pink">Join</button>
				</form>
				<div class="mt-4 flex flex-wrap items-center gap-3">
					<button onclick={() => (ui.startGroup = { trackIds: [], title: 'an empty queue (add songs once it starts)' })} class="pill bg-white px-5 py-2.5 text-pink-text shadow-pink hover:bg-frost hover:text-sea">Start a new session</button>
					<span class="text-sm text-ink/70">or open the menu of a song, album or playlist and choose <b>Start group session</b>.</span>
				</div>
			{:else}
				<h2 class="mt-4 text-3xl font-black tracking-[-0.03em] text-ink sm:text-4xl">Listen together in the app</h2>
				<p class="mt-2 text-ink/80">Group sessions (a shared queue, votes, chat and in-sync playback) run in the Mesic app for desktop and mobile. Install it, sign in to this server, and start or join a session with a code.</p>
			{/if}
		</div>
	</section>
{:else if group.ended}
	<section class="my-6 text-center">
		<p class="eyebrow">Group session {group.recap?.code ?? group.code}</p>
		<h1 class="h-display mt-2 text-4xl lg:text-5xl">Session over</h1>
		<p class="mt-2 text-muted">{endedText(group.ended)}</p>
	</section>
	<div class="mx-auto max-w-2xl">
		{#if group.recap}
			{@const r = group.recap}
			<div class="mb-5 grid grid-cols-3 gap-3 text-center">
				<div class="rounded-card bg-white p-4 shadow-pink"><div class="text-3xl font-black tracking-tight text-primary">{r.tracks_played.length}</div><div class="text-xs font-semibold text-muted">songs played</div></div>
				<div class="rounded-card bg-white p-4 shadow-pink"><div class="text-3xl font-black tracking-tight text-primary">{r.contributors.length}</div><div class="text-xs font-semibold text-muted">contributors</div></div>
				<div class="rounded-card bg-white p-4 shadow-pink"><div class="text-3xl font-black tracking-tight text-primary">{Math.max(1, Math.round((r.ended_at - r.started_at) / 60))}</div><div class="text-xs font-semibold text-muted">minutes</div></div>
			</div>
			{#if r.contributors.length}
				<h2 class="eyebrow mb-2 px-1">Who added what</h2>
				<ul class="list-card mb-5 overflow-hidden">
					{#each r.contributors as c, i (c.member_id)}
						<li class="flex items-center justify-between gap-3 px-4 py-2.5 text-sm"><span class="flex items-center gap-2 font-semibold"><span class="grid h-7 w-7 place-items-center rounded-full text-[11px] font-black uppercase {tintFor(c.name)}" aria-hidden="true">{c.name.slice(0, 1)}</span>{i === 0 ? '🏆 ' : ''}{c.name}</span><span class="text-muted">{c.tracks_added} song{c.tracks_added === 1 ? '' : 's'}</span></li>
					{/each}
				</ul>
			{/if}
			{#if r.tracks_played.length}
				<h2 class="eyebrow mb-2 px-1">Played</h2>
				<ol class="list-card mb-5 overflow-hidden">
					{#each r.tracks_played as id, i (i)}
						{@const t = group.tracks[id]}
						<li class="flex items-center gap-3 px-3 py-2 text-sm"><Cover id={t?.cover_id} size={96} class="h-9 w-9 shrink-0" /><span class="min-w-0 truncate">{t ? `${t.title} · ${t.artist}` : `Track ${id}`}</span></li>
					{/each}
				</ol>
				{#if !group.guest}
					{#if savedId}
						<a href="/playlist/{savedId}" class="pill pill-ghost mb-4 w-full py-2.5">Open the playlist</a>
					{:else}
						<div class="mb-4 flex gap-2">
							<label class="sr-only" for="save-name">Playlist name</label>
							<input id="save-name" bind:value={saveName} placeholder="Group session {r.code}" class="min-w-0 flex-1 rounded-full bg-white px-4 py-2.5" />
							<button onclick={save} class="pill pill-primary px-5">Save as playlist</button>
						</div>
					{/if}
				{/if}
			{/if}
		{/if}
		<button onclick={done} class="pill pill-ghost w-full py-2.5">Done</button>
	</div>
{:else if st}
	{#if ui.wide}
		<div class="mt-6 grid grid-cols-[minmax(0,0.9fr)_minmax(0,1.1fr)] items-start gap-6">
			<div class="sticky top-4 space-y-4">
				{@render header(st)}
				{@render nowPlaying(st)}
				<button onclick={leave} class="pill pill-ghost w-full py-2.5">Leave session</button>
			</div>
			<div class="min-w-0">{@render panel(st)}</div>
		</div>
	{:else}
		<div class="mt-4 space-y-4">
			{@render header(st)}
			{@render nowPlaying(st)}
		</div>
		<div class="mt-4">{@render panel(st)}</div>
		<button onclick={leave} class="pill pill-ghost mt-6 w-full py-2.5">Leave session</button>
	{/if}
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
