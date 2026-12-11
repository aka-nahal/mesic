<script lang="ts">
	// Now Playing. Desktop: a panel over the sidebar and content (the player bar below keeps the
	// transport), art and actions on the left, Up next / Lyrics on the right. Phone: a full-height
	// sheet sliding up from the mini player with Song, Lyrics and Up next tabs.
	// It is a shallow history entry (page.state.sheet): Back, Escape, the collapse button and a drag
	// down close it; /now opens it as a deep link.
	import { tick } from 'svelte';
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { confirmState } from '$lib/confirm.svelte';
	import { radio } from '$lib/discovery';
	import { enterFullscreen, fullscreen } from '$lib/fullscreen.svelte';
	import { nowLyrics } from '$lib/nowlyrics.svelte';
	import { playback } from '$lib/playback.svelte';
	import { share } from '$lib/social';
	import { isLiked, toggleLike } from '$lib/likes.svelte';
	import { toast } from '$lib/toast.svelte';
	import type { PlayFromKind } from '$lib/types';
	import { addToPlaylist, closeSheet, ui, type SheetTab } from '$lib/ui.svelte';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	import LyricsView from './LyricsView.svelte';
	import Menu, { type MenuItem } from './Menu.svelte';
	import QualityChip from './quality/QualityChip.svelte';
	import SeekBar from './SeekBar.svelte';
	import Sheet from './Sheet.svelte';
	import Stars from './Stars.svelte';
	import UpNextList from './UpNextList.svelte';

	const open = $derived(!!page.state.sheet);
	const t = $derived(playback.current);
	const peek = $derived(ui.sheetPeek);
	const shown = $derived(open || peek !== null);
	const lyrics = $derived(shown ? nowLyrics.lyrics : null);

	// ---------- tabs ----------
	/** Phone: Song / Lyrics / Up next. Desktop side panel: Up next / Lyrics. */
	const tab = $derived.by((): SheetTab => {
		const want = ui.sheetTab === 'lyrics' && !lyrics && nowLyrics.loaded ? (ui.wide ? 'queue' : 'art') : ui.sheetTab;
		if (ui.wide && want === 'art') return lyrics ? 'lyrics' : 'queue';
		return want;
	});

	// ---------- playing from ----------
	const KIND: Record<PlayFromKind, string> = {
		album: 'album', playlist: 'playlist', mix: 'mix', artist: 'artist', search: 'search', liked: 'your library',
		radio: 'radio', history: 'history', friends: 'friends', home: 'home', queue: 'queue'
	};
	const fromLabel = $derived(playback.from ? `Playing from ${KIND[playback.from.kind] ?? playback.from.kind}` : 'Now playing');

	// ---------- like (shared with every other heart) ----------
	const liked = $derived(isLiked(t));
	const like = () => t && void toggleLike(t);

	// ---------- sleep timer ----------
	let now = $state(Date.now());
	$effect(() => {
		if (!shown || typeof playback.sleep !== 'number') return;
		const i = setInterval(() => (now = Date.now()), 15_000);
		now = Date.now();
		return () => clearInterval(i);
	});
	const sleepLeft = $derived(typeof playback.sleep === 'number' ? Math.max(1, Math.ceil((playback.sleep - now) / 60_000)) : null);
	const sleepItems = $derived<MenuItem[]>([
		...[15, 30, 45, 60].map((m) => ({ label: `${m} minutes`, icon: 'timer' as const, onclick: () => (playback.setSleep(m), toast(`Sleep timer: ${m} minutes`)) })),
		{ label: 'End of track', icon: 'music-note', onclick: () => (playback.setSleep('track'), toast('Stops at the end of this song')) },
		...(playback.sleep !== null ? [{ label: 'Turn off timer', icon: 'close' as const, onclick: () => playback.setSleep(null) }] : [])
	]);

	async function startRadio() {
		const cur = t;
		if (!cur) return;
		const more = await radio({ track: cur.id }, [cur.id]).catch(() => []);
		if (!more.length) return toast('No radio for this song yet');
		await playback.playTracks([cur, ...more.filter((x) => x.id !== cur.id)], 0, false, { kind: 'radio', title: `${cur.title} radio` });
	}
	let rating = $state(false);
	const moreItems = $derived<MenuItem[]>(
		t
			? [
					{ label: 'Go to album', icon: 'album', href: `/album/${t.album_id}` },
					{ label: 'Go to artist', icon: 'person', href: `/artist/${t.artist_id}` },
					{ label: 'Start radio', icon: 'radio', onclick: () => void startRadio() },
					...(ui.wide
						? [{ label: 'Full-screen lyrics', icon: 'lyrics' as const, disabled: !lyrics, onclick: () => enterFullscreen({ lyrics: true }) }]
						: [
								{ label: 'Share', icon: 'share' as const, onclick: () => void share('track', t.id) },
								{ label: 'Rate', icon: 'star' as const, onclick: () => (rating = true) },
								{ label: 'Add to playlist', icon: 'playlist-add' as const, onclick: () => addToPlaylist([t]) }
							])
				]
			: []
	);

	// ---------- open / close, focus ----------
	let sheetEl = $state<HTMLElement>();
	let closeBtn = $state<HTMLButtonElement>();
	let returnFocus: HTMLElement | null = null;
	let openedAt = '';
	let wasOpen = false;
	let closing = $state(false);
	$effect(() => {
		if (open === wasOpen) return;
		wasOpen = open;
		if (open) {
			returnFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null;
			openedAt = page.url.pathname;
			void tick().then(() => closeBtn?.focus({ preventScroll: true }));
		} else {
			closing = false;
			dragY = null;
			const el = page.url.pathname === openedAt ? returnFocus : null;
			returnFocus = null;
			requestAnimationFrame(() => {
				if (el?.isConnected && el !== document.body) el.focus({ preventScroll: true });
				else if (document.activeElement instanceof HTMLElement && sheetEl?.contains(document.activeElement)) document.activeElement.blur();
			});
		}
	});

	/** A link inside replaces Now Playing's history entry, so Back skips the closed view. */
	function onLinkClick(e: MouseEvent) {
		if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
		const a = (e.target as Element | null)?.closest?.('a[href]') as HTMLAnchorElement | null;
		if (!a || a.target || a.origin !== location.origin || !page.state.sheet) return;
		e.preventDefault();
		void goto(a.pathname + a.search + a.hash, { replaceState: true });
	}

	function close() {
		closing = true;
		closeSheet();
	}

	function onkeydown(e: KeyboardEvent) {
		if (e.key === 'Escape' && open && !confirmState.open && !ui.modals && !document.documentElement.hasAttribute('data-stage') && !e.defaultPrevented) {
			e.preventDefault();
			close();
		}
	}

	/** Phone: keep Tab inside the sheet. */
	function trap(e: KeyboardEvent) {
		if (ui.wide || e.key !== 'Tab' || !sheetEl) return;
		const f = [...sheetEl.querySelectorAll<HTMLElement>('a[href], button:not(:disabled), input:not(:disabled), [tabindex]:not([tabindex="-1"])')].filter((el) => el.offsetParent !== null || el === document.activeElement);
		if (!f.length) return;
		const first = f[0], last = f[f.length - 1];
		if (e.shiftKey && document.activeElement === first) {
			e.preventDefault();
			last.focus();
		} else if (!e.shiftKey && document.activeElement === last) {
			e.preventDefault();
			first.focus();
		}
	}

	// ---------- phone: drag down on the header or the art to close ----------
	let dragY = $state<number | null>(null);
	/** `sideways`: the gesture went sideways first (a swipe on the art), so it never closes. */
	let drag: { x: number; y: number; t: number; sideways: boolean } | null = null;
	function hdown(e: PointerEvent) {
		if (ui.wide || e.button !== 0) return;
		drag = { x: e.clientX, y: e.clientY, t: performance.now(), sideways: false };
	}
	function hmove(e: PointerEvent) {
		if (!drag || drag.sideways) return;
		const dx = Math.abs(e.clientX - drag.x), dy = e.clientY - drag.y;
		if (dragY === null) {
			if (dx >= 8 && dx > dy) return void (drag.sideways = true);
			if (dy < 8) return;
			(e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
		}
		dragY = Math.max(0, dy);
	}
	function hup() {
		if (!drag) return;
		const dy = dragY ?? 0, v = dy / Math.max(1, performance.now() - drag.t);
		drag = null;
		if (dragY === null) return;
		if (dy > innerHeight * 0.2 || v > 0.7) close();
		dragY = null;
	}

	// ---------- art: swipe sideways skips, double-click goes full screen ----------
	let swipe: { x: number; y: number } | null = null;
	function adown(e: PointerEvent) {
		swipe = { x: e.clientX, y: e.clientY };
		hdown(e);
	}
	function aup(e: PointerEvent) {
		const s = swipe;
		swipe = null;
		const wasDragging = dragY !== null;
		hup();
		if (!s || wasDragging) return;
		const dx = e.clientX - s.x;
		// Mostly sideways (thumbs drift up or down a little on the way).
		if (Math.abs(dx) < Math.abs(e.clientY - s.y) * 1.2) return;
		if (dx < -60) playback.next();
		else if (dx > 60) playback.prev();
	}

	const transform = $derived(
		ui.wide
			? undefined
			: closing
				? 'translateY(100%)'
				: open
					? `translateY(${dragY ?? 0}px)`
					: peek !== null
						? `translateY(calc(100% - ${peek}px))`
						: 'translateY(100%)'
	);
	const dragging = $derived(!ui.wide && (dragY !== null || (!open && peek !== null)));
	/** Phone sheet: the mini player and tab bar fade as it rises (0 closed → 1 open). */
	$effect(() => {
		const v = ui.wide ? 0 : open ? (dragY !== null ? Math.max(0, 1 - dragY / innerHeight) : 1) : peek !== null ? Math.min(1, peek / innerHeight) : 0;
		document.documentElement.style.setProperty('--sheet-v', String(v));
	});

	/** Phone in landscape (short and wide): art beside the controls. */
	const landscape = $derived(!ui.wide && ui.phoneLandscape);
	let phoneW = $state(400);

	const phoneTabs = [
		{ v: 'art', label: 'Song' },
		{ v: 'lyrics', label: 'Lyrics' },
		{ v: 'queue', label: 'Up next' }
	] as const;
	const sideTabs = [
		{ v: 'queue', label: 'Up next' },
		{ v: 'lyrics', label: 'Lyrics' }
	] as const;
</script>

<svelte:window {onkeydown} />

<div
	bind:this={sheetEl}
	role={ui.wide ? 'region' : 'dialog'}
	aria-modal={ui.wide ? undefined : 'true'}
	data-player-sheet
	aria-label="Now playing"
	tabindex="-1"
	inert={!shown || fullscreen.on}
	onkeydown={trap}
	onclick={onLinkClick}
	class="np fixed z-30 overflow-hidden text-fg {ui.wide ? 'desk inset-x-2 top-2 bottom-[88px] rounded-md' : 'phone inset-0'} {dragging ? 'dragging' : ''} {shown ? 'shown' : ''} {closing ? 'closing' : ''}"
	style:transform
	style:border-radius={!ui.wide && (dragging || closing) ? '28px 28px 0 0' : undefined}
>
	<!-- palette backdrop: gradient, two drifting glow blobs, a fade to the page at the bottom -->
	<div class="backdrop absolute inset-0" aria-hidden="true">
		<div class="blob shell-anim a"></div>
		<div class="blob shell-anim b"></div>
		<div class="absolute inset-x-0 bottom-0 h-1/3 bg-gradient-to-b from-transparent to-bg/70"></div>
	</div>

	{#if ui.wide}
		{@render desktop()}
	{:else}
		{@render phone()}
	{/if}
</div>

<Sheet open={rating} onclose={() => (rating = false)} title="Rate this song" width="sm">
	<div class="flex justify-center px-6 py-2">{#if t}<Stars trackId={t.id} size={32} />{/if}</div>
</Sheet>

{#snippet fromLine(center: boolean)}
	<div class="min-w-0 {center ? 'text-center' : ''}">
		<p class="eyebrow truncate text-fg/70">{fromLabel}</p>
		{#if playback.from}
			{#if playback.from.href}
				<a href={playback.from.href} class="block truncate text-[14px] font-bold hover:underline">{playback.from.title}</a>
			{:else}
				<p class="truncate text-[14px] font-bold">{playback.from.title}</p>
			{/if}
		{/if}
	</div>
{/snippet}

{#snippet artwork(cls: string)}
	{#if t}
		<div class="art relative aspect-square touch-pan-y {cls}" role="presentation" onpointerdown={adown} onpointermove={hmove} onpointerup={aup} onpointercancel={hup} ondblclick={() => ui.wide && enterFullscreen()}>
			<Cover id={t.cover_id} size={640} radius="art-hero" class="h-full w-full shadow-art" alt="{t.album} cover" />
		</div>
	{/if}
{/snippet}

{#snippet likeBtn(cls: string, size: number)}
	<button type="button" class="{cls} after:hidden {liked ? 'text-accent-strong' : ''}" aria-pressed={liked} aria-label={liked ? 'Remove from Liked Songs' : 'Save to Liked Songs'} onclick={like}>
		<Icon name={liked ? 'heart-fill' : 'heart'} {size} />
	</button>
{/snippet}

{#snippet sleepBtn(cls: string)}
	<div class="relative flex flex-col items-center">
		<Menu items={sleepItems} label="Sleep timer" icon="moon" size={22} triggerClass="{cls} {playback.sleep !== null ? 'text-accent-strong' : ''}" title="Sleep timer" />
		{#if sleepLeft}<span class="pointer-events-none absolute -bottom-4 text-[11px] font-semibold whitespace-nowrap text-accent-strong">{sleepLeft} min</span>{:else if playback.sleep === 'track'}<span class="pointer-events-none absolute -bottom-4 text-[11px] font-semibold whitespace-nowrap text-accent-strong">End of song</span>{/if}
	</div>
{/snippet}

{#snippet desktop()}
	<div class="relative flex h-full flex-col">
		<div class="flex items-center gap-3 px-4 pt-4">
			<button bind:this={closeBtn} type="button" onclick={close} aria-label="Close now playing" title="Close now playing (Esc)" class="icon-btn bg-fg/10 text-fg hover:bg-fg/15"><Icon name="chevron-down" size={26} /></button>
			{@render fromLine(false)}
		</div>
		{#if t}
			<div class="flex min-h-0 flex-1 gap-6 overflow-y-auto px-6 pb-6 {ui.wider ? '' : 'max-[1099px]:flex-col'}" style="--side: {ui.wider ? 440 : 400}px">
				<div class="relative flex min-w-0 flex-1 flex-col items-center">
					<button type="button" class="icon-btn absolute top-0 right-0 text-fg/80" aria-label="Full screen" title="Full screen (F)" onclick={() => enterFullscreen()}><Icon name="fullscreen" size={22} /></button>
					<!-- my-auto centres it while it fits and (unlike justify-center) never pushes it out of
					     the top of the scroll area; the art leaves room for the rows under it (~270 px plus
					     the header, the player bar and the padding). -->
					<div class="my-auto flex w-full max-w-[560px] flex-col items-center">
						{@render artwork('w-[clamp(200px,calc(100dvh-460px),520px)] max-w-full')}
						<h1 class="mt-8 line-clamp-2 text-center text-headline-lg" title={t.title}>{t.title}</h1>
						<p class="mt-2 flex flex-wrap items-center justify-center gap-x-2 text-center text-[15px] font-semibold text-fg-2">
							<a href="/artist/{t.artist_id}" class="text-fg hover:underline">{t.artist}</a><span aria-hidden="true">·</span><a href="/album/{t.album_id}" class="hover:text-fg hover:underline">{t.album}</a>{#if t.year}<span aria-hidden="true">·</span><span>{t.year}</span>{/if}
						</p>
						<div class="mt-6 flex flex-wrap items-center justify-center gap-2.5">
							{@render likeBtn('icon-btn h-11 w-11 bg-fg/8 text-fg', 24)}
							<button type="button" class="icon-btn h-11 w-11 bg-fg/8 text-fg" aria-label="Add to playlist" onclick={() => t && addToPlaylist([t])}><Icon name="playlist-add" size={24} /></button>
							<button type="button" class="icon-btn h-11 w-11 bg-fg/8 text-fg" aria-label="Share" onclick={() => t && share('track', t.id)}><Icon name="share" size={22} /></button>
							<div class="flex h-11 items-center rounded-full bg-fg/8 px-2.5"><Stars trackId={t.id} /></div>
							{@render sleepBtn('icon-btn h-11 w-11 text-fg')}
							<Menu items={moreItems} label="More options" triggerClass="icon-btn h-11 w-11 bg-fg/8 text-fg" />
						</div>
						<div class="mt-7"><QualityChip detail /></div>
					</div>
				</div>
				<section class="side flex min-h-[320px] shrink-0 flex-col rounded-lg bg-fg/6 p-4 backdrop-blur-xl" aria-label="Up next and lyrics">
					<div class="mb-3 flex items-center gap-2">
						<div class="seg" role="tablist" aria-label="Side panel">
							{#each sideTabs as x (x.v)}
								<button type="button" role="tab" id="np-tab-{x.v}" aria-selected={tab === x.v} aria-controls="np-panel" disabled={x.v === 'lyrics' && !lyrics} onclick={() => (ui.sheetTab = x.v)} class="seg-option min-h-9 px-4">{x.label}</button>
							{/each}
						</div>
						<span class="flex-1"></span>
						<button type="button" class="icon-btn icon-btn-sm" aria-label="Full-screen lyrics" title="Full-screen lyrics" disabled={!lyrics} onclick={() => enterFullscreen({ lyrics: true })}><Icon name="expand" size={18} /></button>
					</div>
					<div id="np-panel" role="tabpanel" aria-labelledby="np-tab-{tab}" class="flex min-h-0 flex-1 flex-col overflow-y-auto">
						{#if tab === 'lyrics' && lyrics}
							<LyricsView {lyrics} positionMs={playback.positionMs} size="panel" onseek={(ms) => playback.seek(ms)} class="flex-1 px-1" />
						{:else}
							<UpNextList />
						{/if}
					</div>
				</section>
			</div>
		{:else}
			<p class="m-auto text-fg-2">Nothing playing</p>
		{/if}
	</div>
{/snippet}

{#snippet phoneHeader()}
	<div class="flex shrink-0 touch-none items-center gap-1 py-2 select-none" role="presentation" onpointerdown={hdown} onpointermove={hmove} onpointerup={hup} onpointercancel={hup}>
		<button bind:this={closeBtn} type="button" onclick={close} aria-label="Close now playing" class="icon-btn -ml-2 text-fg"><Icon name="chevron-down" size={28} /></button>
		<div class="min-w-0 flex-1">{@render fromLine(true)}</div>
		<button type="button" class="icon-btn text-fg" aria-label="Full screen" disabled={!t} onclick={() => enterFullscreen()}><Icon name="fullscreen" size={22} /></button>
		<Menu items={moreItems} label="More options" triggerClass="icon-btn -mr-2 text-fg" title={t?.title} />
	</div>
{/snippet}

{#snippet phoneTabBar(cls: string)}
	<div class="seg mx-auto flex w-full max-w-[320px] shrink-0 {cls}" role="tablist" aria-label="Now playing view">
		{#each phoneTabs as x (x.v)}
			<button type="button" role="tab" id="np-ptab-{x.v}" aria-selected={tab === x.v} aria-controls="np-stage" disabled={x.v === 'lyrics' && !lyrics} onclick={() => (ui.sheetTab = x.v)} class="seg-option min-h-9 px-3">{x.label}</button>
		{/each}
	</div>
{/snippet}

{#snippet titleRow(size: number)}
	{#if t}
		<div class="flex shrink-0 items-center gap-2">
			<div class="min-w-0 flex-1">
				<p class="truncate leading-tight font-extrabold tracking-[-0.5px]" style="font-size: {size}px">{t.title}</p>
				<a href="/artist/{t.artist_id}" class="block truncate text-[15px] text-fg-2 hover:underline">{t.artist}</a>
			</div>
			<button type="button" class="icon-btn icon-btn-sm text-fg" aria-label="Add to playlist" onclick={() => t && addToPlaylist([t])}><Icon name="playlist-add" size={24} /></button>
			{@render likeBtn('icon-btn icon-btn-sm text-fg', 24)}
		</div>
	{/if}
{/snippet}

{#snippet phoneControls(play: number, compact: boolean)}
	{#if t}
		<SeekBar pos={playback.positionMs} duration={t.duration_ms} onseek={(ms) => playback.seek(ms)} times="below" remaining class={compact ? 'mt-2' : 'mt-4'} />
		<div class="flex shrink-0 items-center justify-between {compact ? '' : 'mt-2'}">
			<button type="button" class="icon-btn icon-btn-lg h-11 w-11 text-fg" aria-label="Shuffle" aria-pressed={playback.shuffle} onclick={() => playback.toggleShuffle()}><Icon name="shuffle" size={24} /></button>
			<button type="button" class="icon-btn icon-btn-lg text-fg" aria-label="Previous" onclick={() => playback.prev()}><Icon name="prev" size={compact ? 30 : 36} /></button>
			<button type="button" class="play-btn" style="width: {play}px; height: {play}px" aria-label={playback.playing ? 'Pause' : 'Play'} onclick={() => playback.toggle()}><Icon name={playback.playing ? 'pause' : 'play'} size={Math.round(play * 0.55)} /></button>
			<button type="button" class="icon-btn icon-btn-lg text-fg" aria-label="Next" onclick={() => playback.next()}><Icon name="next" size={compact ? 30 : 36} /></button>
			<button type="button" class="icon-btn icon-btn-lg h-11 w-11 text-fg" aria-label="Repeat: {playback.q.repeat}" aria-pressed={playback.q.repeat !== 'off'} onclick={() => playback.cycleRepeat()}><Icon name={playback.q.repeat === 'one' ? 'repeat-one' : 'repeat'} size={24} /></button>
		</div>
		{#if playback.error}<p class="mt-1 truncate text-center text-body-sm text-bad" role="alert">{playback.error}</p>{/if}
		<div class="flex shrink-0 items-center gap-2 {compact ? 'mt-1' : 'mt-3'}">
			<!-- the chip's detail ("AAC 256 kbps") only where there is room for it and the buttons -->
			<div class="min-w-0 flex-1 overflow-hidden"><QualityChip detail={phoneW >= 360} /></div>
			{@render sleepBtn('icon-btn text-fg')}
			<button type="button" class="icon-btn text-fg" aria-label="Share" onclick={() => t && share('track', t.id)}><Icon name="share" size={22} /></button>
		</div>
	{/if}
{/snippet}

{#snippet phone()}
	{#if landscape}
		<!-- Phone landscape: the tab's content (art, lyrics or up next) left, the controls right. -->
		<div class="relative flex h-full gap-5 pt-[max(8px,env(safe-area-inset-top))] pb-[max(8px,env(safe-area-inset-bottom))]" style="padding-left: max(16px, env(safe-area-inset-left)); padding-right: max(16px, env(safe-area-inset-right))" bind:clientWidth={phoneW}>
			{#if t}
				<div id="np-stage" role="tabpanel" aria-labelledby="np-ptab-{tab}" class="flex min-h-0 min-w-0 flex-col justify-center {tab === 'art' || (tab === 'lyrics' && !lyrics) ? 'shrink-0' : 'flex-1'}">
					{#if tab === 'queue'}
						<UpNextList class="min-h-0 flex-1 overflow-y-auto py-2" />
					{:else if tab === 'lyrics' && lyrics}
						<LyricsView {lyrics} positionMs={playback.positionMs} size="sheet" onseek={(ms) => playback.seek(ms)} class="min-h-0 flex-1" />
					{:else}
						{@render artwork('h-full')}
					{/if}
				</div>
				<div class="flex min-h-0 min-w-0 flex-1 flex-col overflow-y-auto">
					{@render phoneHeader()}
					{@render phoneTabBar('mb-2')}
					<div class="mt-auto">
						{@render titleRow(20)}
						{@render phoneControls(56, true)}
					</div>
				</div>
			{:else}
				<div class="flex min-w-0 flex-1 flex-col">
					{@render phoneHeader()}
					<p class="m-auto text-fg-2">Nothing playing</p>
				</div>
			{/if}
		</div>
	{:else}
		<div class="relative mx-auto flex h-full max-w-[640px] flex-col pt-[env(safe-area-inset-top)] pb-[max(16px,env(safe-area-inset-bottom))]" style="padding-left: max(24px, env(safe-area-inset-left)); padding-right: max(24px, env(safe-area-inset-right))" bind:clientWidth={phoneW}>
			{@render phoneHeader()}
			{#if t}
				{@render phoneTabBar('mt-1 mb-4')}
				<!-- Scrolls only when even the smallest art doesn't leave room (big text, short screens). -->
				<div id="np-stage" role="tabpanel" aria-labelledby="np-ptab-{tab}" class="flex min-h-0 flex-1 flex-col {tab === 'queue' ? '' : 'overflow-y-auto'}">
					{#if tab === 'queue'}
						<UpNextList class="min-h-0 flex-1 overflow-y-auto pb-4" />
					{:else}
						{#if tab === 'lyrics' && lyrics}
							<div class="flex shrink-0 items-center gap-3 pb-3">
								<Cover id={t.cover_id} size={96} radius="art-sm" class="h-12 w-12 shrink-0" />
								<div class="min-w-0 flex-1">
									<p class="truncate text-[16px] font-extrabold">{t.title}</p>
									<p class="truncate text-[14px] text-fg-2">{t.artist}</p>
								</div>
								{@render likeBtn('icon-btn icon-btn-sm text-fg', 22)}
							</div>
							<LyricsView {lyrics} positionMs={playback.positionMs} size="sheet" onseek={(ms) => playback.seek(ms)} class="min-h-[160px] flex-1" />
						{:else}
							<!-- The art is the biggest square the space allows (never cropped). -->
							<div class="art-slot flex min-h-[120px] flex-1 items-center justify-center">
								{@render artwork('art-fit')}
							</div>
							<div class="mt-6">{@render titleRow(24)}</div>
						{/if}
						{@render phoneControls(72, false)}
					{/if}
				</div>
			{:else}
				<p class="m-auto text-fg-2">Nothing playing</p>
			{/if}
		</div>
	{/if}
{/snippet}

<style>
	.np {
		visibility: hidden;
		will-change: transform, opacity;
	}
	.backdrop {
		background: linear-gradient(180deg, var(--pal-backdrop), var(--pal-deep));
	}
	.blob {
		position: absolute;
		width: 70%;
		aspect-ratio: 1;
		border-radius: 999px;
		background: radial-gradient(closest-side, color-mix(in srgb, var(--pal-glow) 35%, transparent), transparent);
		filter: blur(40px);
		animation: m-drift-a 40s ease-in-out infinite;
		animation-play-state: paused;
	}
	.blob.a {
		top: -20%;
		left: -15%;
	}
	.blob.b {
		right: -20%;
		bottom: -10%;
		animation-name: m-drift-b;
	}
	.np.shown .blob {
		animation-play-state: running;
	}
	.side {
		width: var(--side);
	}
	.art-slot {
		container-type: size;
	}
	.art-slot :global(.art-fit) {
		width: min(100cqw, 100cqh);
	}
	@media (max-width: 1099px) {
		.side {
			width: 100%;
		}
	}
	/* phone: slide up */
	.phone {
		transition:
			transform var(--dur-slow) var(--ease-soft),
			border-radius var(--dur-medium),
			visibility 0s linear var(--dur-slow);
	}
	.phone.shown {
		visibility: visible;
		transition:
			transform var(--dur-slow) var(--ease-soft),
			border-radius var(--dur-medium),
			visibility 0s;
	}
	.phone.dragging {
		transition: none;
	}
	/* desktop: fade and rise */
	.desk {
		opacity: 0;
		transform: translateY(4%);
		transition:
			opacity var(--dur-medium) var(--ease-emphasized),
			transform var(--dur-medium) var(--ease-emphasized),
			visibility 0s linear var(--dur-medium);
	}
	.desk.shown {
		visibility: visible;
		opacity: 1;
		transform: none;
		transition:
			opacity var(--dur-medium) var(--ease-emphasized),
			transform var(--dur-medium) var(--ease-emphasized),
			visibility 0s;
	}
	@media (prefers-reduced-motion: reduce) {
		.phone,
		.phone.shown {
			transition: visibility 0s;
		}
		.desk,
		.desk.shown {
			transform: none;
			transition:
				opacity var(--dur-fast),
				visibility 0s linear var(--dur-fast);
		}
		.blob {
			animation: none;
		}
	}
</style>
