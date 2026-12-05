<script lang="ts">
	// The full player: a sheet that slides up over the app from the mini player (or the desktop
	// bar). It is a shallow history entry (page.state.sheet): Back, Escape, the close button and
	// a drag down on its header all close it. /now opens it as a deep link.
	import { tick } from 'svelte';
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { acquireCover, api } from '$lib/api';
	import { dominantColor } from '$lib/color';
	import { lineAt } from '$lib/lyrics';
	import { playback } from '$lib/playback.svelte';
	import type { Lyrics } from '$lib/types';
	import Cover from './Cover.svelte';
	import Icon from './Icon.svelte';
	import Stars from './Stars.svelte';
	import WaveSeek from './WaveSeek.svelte';
	import { group, REACTIONS } from '$lib/group.svelte';
	import { share } from '$lib/social';
	import { closeSheet, ui, type SheetTab } from '$lib/ui.svelte';
	import { isTauri } from '$lib/platform';
	import { confirmState } from '$lib/confirm.svelte';

	const open = $derived(!!page.state.sheet);
	const t = $derived(playback.current);
	const peek = $derived(ui.sheetPeek);
	const shown = $derived(open || peek !== null);

	// ---------- artwork tint ----------
	/** Artwork colour with fixed lightness, so ink text on the mixed background stays AA. */
	let tint = $state<string | null>(null);
	let tintFor: string | null | undefined = undefined;
	function normalize(rgb: string): string {
		const [r, g, b] = (rgb.match(/\d+/g) ?? ['212', '42', '108']).map((v) => Number(v) / 255);
		const max = Math.max(r, g, b), min = Math.min(r, g, b), d = max - min;
		let h = 0;
		if (d) h = max === r ? ((g - b) / d) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
		const l = (max + min) / 2;
		const s = d ? d / (1 - Math.abs(2 * l - 1)) : 0;
		return `hsl(${Math.round(((h * 60) + 360) % 360)} ${Math.round(Math.min(0.78, Math.max(0.35, s)) * 100)}% 55%)`;
	}
	$effect(() => {
		const cover = t?.cover_id;
		if (!shown || cover === tintFor) return;
		tintFor = cover;
		tint = null;
		// The smallest size works for a 32x32 sample; the cache hands back a larger copy it already
		// has (the mini player's or the sheet's own artwork) instead of fetching again.
		const lease = acquireCover(cover, 96);
		lease?.url
			.then((u) => (u ? dominantColor(u) : Promise.reject()))
			.then((c) => cover === t?.cover_id && (tint = normalize(c)))
			.catch(() => {})
			.finally(() => lease.release());
	});
	const glow = $derived(tint ?? 'var(--color-hot)');
	const wash = $derived(`color-mix(in srgb, ${glow} 22%, var(--color-frost))`);

	// ---------- lyrics (fetched once the sheet shows) ----------
	let lyr = $state<{ id: number; data: Lyrics } | null>(null);
	let lyricsFor: number | undefined = undefined;
	$effect(() => {
		const id = t?.id;
		if (!shown || !id || id === lyricsFor) return;
		lyricsFor = id;
		api.lyrics(id).then((l) => (lyr = { id, data: l })).catch(() => {});
	});
	const lyrics = $derived(lyr && lyr.id === t?.id ? lyr.data : null);
	let lyricsEl = $state<HTMLElement>();
	const active = $derived(lyrics?.synced ? lineAt(lyrics.lines, playback.pos) : -1);
	const reduced = typeof matchMedia !== 'undefined' && matchMedia('(prefers-reduced-motion: reduce)').matches;
	let userScrolled = 0;
	const markScroll = () => (userScrolled = Date.now());
	$effect(() => {
		const el = lyricsEl;
		if (!el) return;
		const o = { passive: true };
		el.addEventListener('wheel', markScroll, o);
		el.addEventListener('touchmove', markScroll, o);
		return () => {
			el.removeEventListener('wheel', markScroll);
			el.removeEventListener('touchmove', markScroll);
		};
	});
	$effect(() => {
		if (active >= 0 && Date.now() - userScrolled > 4000) lyricsEl?.children[active]?.scrollIntoView({ block: 'center', behavior: reduced ? 'auto' : 'smooth' });
	});

	/** What the stage (narrow) or side panel (wide) shows. */
	const tab = $derived.by((): SheetTab => {
		const want = ui.sheetTab === 'lyrics' && !lyrics ? (ui.wide ? 'queue' : 'art') : ui.sheetTab;
		return ui.wide && want === 'art' ? (lyrics ? 'lyrics' : 'queue') : want;
	});
	const lyricsShown = $derived(tab === 'lyrics');
	function toggleLyrics() {
		ui.sheetTab = lyricsShown ? (ui.wide ? 'queue' : 'art') : 'lyrics';
	}

	// ---------- up next ----------
	const upcoming = $derived(
		playback.q.items
			.map((it, i) => ({ it, i }))
			.slice(playback.q.index + 1, playback.q.index + 101)
	);
	const groupQueue = $derived(group.st?.queue ?? []);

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
			// after the layout drops `inert` from the page behind
			const el = page.url.pathname === openedAt ? returnFocus : null;
			returnFocus = null;
			requestAnimationFrame(() => {
				if (el?.isConnected && el !== document.body) el.focus({ preventScroll: true });
				else if (document.activeElement instanceof HTMLElement && sheetEl?.contains(document.activeElement)) document.activeElement.blur();
			});
		}
	});

	/** A link inside the sheet replaces the sheet's history entry, so Back skips the closed sheet. */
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
		if (e.key === 'Escape' && open && !ui.devicePicker && !ui.startGroup && !confirmState.open) {
			e.preventDefault();
			close();
		}
	}

	/** Keep Tab inside the sheet while it is open. */
	function trap(e: KeyboardEvent) {
		if (e.key !== 'Tab' || !sheetEl) return;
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

	// ---------- drag down on the header to close ----------
	let dragY = $state<number | null>(null);
	let drag: { y: number; t: number } | null = null;
	function hdown(e: PointerEvent) {
		if (e.button !== 0) return;
		drag = { y: e.clientY, t: performance.now() };
	}
	function hmove(e: PointerEvent) {
		if (!drag) return;
		const dy = e.clientY - drag.y;
		if (dragY === null) {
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

	const transform = $derived(
		closing
			? 'translateY(100%)'
			: open
				? `translateY(${dragY ?? 0}px)`
				: peek !== null
					? `translateY(calc(100% - ${peek}px))`
					: 'translateY(100%)'
	);
	const dragging = $derived(dragY !== null || (!open && peek !== null));

	// ---------- swipe on the cover: next / previous ----------
	let dragX = 0;
	function swipeEnd(e: PointerEvent) {
		const dx = e.clientX - dragX;
		if (dx < -60) playback.next();
		else if (dx > 60) playback.prev();
	}

	const tabs = [
		{ v: 'art', label: 'Artwork' },
		{ v: 'lyrics', label: 'Lyrics' },
		{ v: 'queue', label: 'Up next' }
	] as const;
</script>

<svelte:window {onkeydown} />

<div
	bind:this={sheetEl}
	role="dialog"
	aria-modal="true"
	data-player-sheet
	aria-label="Now playing"
	tabindex="-1"
	inert={!shown}
	onkeydown={trap}
	onclick={onLinkClick}
	class="sheet fixed inset-0 z-30 overflow-hidden text-ink {dragging ? 'dragging' : ''} {shown ? 'shown' : ''}"
	style="transform: {transform}"
>
	<!-- artwork-tinted wash fading into frost -->
	<div class="absolute inset-0 bg-frost transition-[background-color] duration-700" style="background-color: {wash}"></div>
	<div class="absolute inset-0 bg-gradient-to-b from-transparent via-frost/40 to-frost"></div>

	<div class="relative mx-auto flex h-full max-w-7xl flex-col px-5 pt-[env(safe-area-inset-top)] pb-[max(1rem,env(safe-area-inset-bottom))] sm:px-8 lg:px-12">
		<!-- header: the drag handle -->
		<div class="shrink-0 touch-none select-none" role="presentation" onpointerdown={hdown} onpointermove={hmove} onpointerup={hup} onpointercancel={hup}>
			<div class="mx-auto mt-2 h-1.5 w-10 rounded-full bg-ink/15" aria-hidden="true"></div>
			<div class="flex items-center justify-between gap-2 py-2">
				<button bind:this={closeBtn} onclick={close} aria-label="Close now playing" class="grid h-11 w-11 place-items-center rounded-full bg-white/60 transition-colors hover:bg-white"><Icon name="down" size={28} /></button>
				{#if playback.remote}
					<a href={group.active ? '/group' : '/now'} onclick={(e) => !group.active && e.preventDefault()} class="min-w-0 truncate rounded-full bg-white/70 px-3 py-1 text-xs font-bold tracking-[0.14em] text-pink-text uppercase">{playback.remote.label}</a>
				{:else}
					<span class="text-xs font-bold tracking-[0.16em] text-ink uppercase">Now playing</span>
				{/if}
				<a href={group.active ? '/group' : '/queue'} aria-label="Open queue" class="grid h-11 w-11 place-items-center rounded-full bg-white/60 transition-colors hover:bg-white"><Icon name="queue" /></a>
			</div>
		</div>

		{#if t}
			{#if !ui.wide}
				<div class="mx-auto mt-1 mb-3 flex w-full max-w-md rounded-full bg-white/60 p-1 text-sm font-bold" role="tablist" aria-label="Player view">
					{#each tabs as x (x.v)}
						<button
							role="tab"
							id="sheet-tab-{x.v}"
							aria-selected={tab === x.v}
							aria-controls="sheet-stage"
							disabled={x.v === 'lyrics' && !lyrics}
							onclick={() => (ui.sheetTab = x.v)}
							class="flex-1 rounded-full px-3 py-1.5 transition-colors disabled:opacity-40 {tab === x.v ? 'bg-primary text-white shadow-pink' : 'text-pink-text hover:bg-white'}"
						>{x.label}</button>
					{/each}
				</div>
			{/if}

			<div class="flex min-h-0 flex-1 gap-10 {ui.wide ? 'flex-row pb-4' : 'flex-col'}">
				<!-- left / main column -->
				<div class="flex min-h-0 flex-1 flex-col {ui.wide ? 'mx-auto max-w-xl justify-center' : ''}">
					<div id="sheet-stage" role={ui.wide ? undefined : 'tabpanel'} aria-labelledby={ui.wide ? undefined : `sheet-tab-${tab}`} class="flex min-h-0 flex-1 flex-col items-center justify-center">
						{#if !ui.wide && tab === 'lyrics' && lyrics}
							{@render lyricsView()}
						{:else if !ui.wide && tab === 'queue'}
							<div class="w-full max-w-xl flex-1 overflow-y-auto">{@render upNext()}</div>
						{:else}
							{@render art()}
						{/if}
					</div>
					{@render controls()}
				</div>

				{#if ui.wide}
					<!-- right panel: lyrics / up next -->
					<section class="flex min-h-0 w-[min(44%,560px)] shrink-0 flex-col rounded-[28px] bg-white/70 p-5 shadow-pink-lg backdrop-blur" aria-label="Lyrics and up next">
						<div class="mb-3 flex rounded-full bg-mist p-1 text-sm font-bold" role="tablist" aria-label="Side panel">
							{#each tabs.slice(1) as x (x.v)}
								<button
									role="tab"
									id="panel-tab-{x.v}"
									aria-selected={tab === x.v}
									aria-controls="sheet-panel"
									disabled={x.v === 'lyrics' && !lyrics}
									onclick={() => (ui.sheetTab = x.v)}
									class="flex-1 rounded-full px-3 py-1.5 transition-colors disabled:opacity-40 {tab === x.v ? 'bg-primary text-white shadow-pink' : 'text-pink-text hover:bg-white'}"
								>{x.label}</button>
							{/each}
						</div>
						<div id="sheet-panel" role="tabpanel" aria-labelledby="panel-tab-{tab}" class="min-h-0 flex-1 overflow-y-auto">
							{#if tab === 'lyrics' && lyrics}{@render lyricsView()}{:else}{@render upNext()}{/if}
						</div>
					</section>
				{/if}
			</div>
		{:else}
			<p class="m-auto font-semibold text-muted">Nothing playing</p>
		{/if}
	</div>
</div>

{#snippet art()}
	{#if t}
		<div class="relative aspect-square max-h-full w-full max-w-md touch-pan-y {ui.wide ? 'max-w-lg' : ''}" role="presentation" onpointerdown={(e) => (dragX = e.clientX)} onpointerup={swipeEnd}>
			<div class="glow pointer-events-none absolute inset-[8%] rounded-[48px] opacity-70 blur-3xl transition-[background-color] duration-700" style="background-color: {glow}" aria-hidden="true"></div>
			<Cover id={t.cover_id} size={600} class="relative h-full w-full rounded-[28px] shadow-pink-lg" />
			{#each group.floating as f (f.id)}
				<span class="float pointer-events-none absolute bottom-4 text-4xl" style="left: {f.x}%" aria-hidden="true">{f.emoji}</span>
			{/each}
		</div>
	{/if}
{/snippet}

{#snippet lyricsView()}
	{#if lyrics}
		<div bind:this={lyricsEl} class="w-full flex-1 space-y-4 overflow-y-auto py-8 text-2xl font-extrabold tracking-tight lg:text-3xl" aria-label="Lyrics">
			{#each lyrics.lines as l, i (i)}
				{#if l.time_ms !== null}
					<button class="block rounded-xl text-left transition-colors hover:text-sea {i === active ? 'text-primary' : 'text-muted'}" onclick={() => playback.seek(l.time_ms!)}>{l.text || '♪'}</button>
				{:else}
					<p class="text-ink">{l.text}</p>
				{/if}
			{/each}
		</div>
	{/if}
{/snippet}

{#snippet upNext()}
	{#if group.active}
		<ol class="space-y-1">
			{#each groupQueue as q (q.item_id)}
				{@const gt = group.trackOf(q)}
				<li class="flex items-center gap-3 rounded-2xl p-1.5">
					<Cover id={gt.cover_id} size={96} class="h-11 w-11 shrink-0" />
					<div class="min-w-0 flex-1">
						<div class="truncate font-semibold">{gt.title}</div>
						<div class="truncate text-xs text-muted">{gt.artist}{gt.artist ? ' · ' : ''}added by {q.added_by_name}</div>
					</div>
				</li>
			{:else}
				<li class="py-6 text-center text-sm text-muted">The group queue is empty.</li>
			{/each}
		</ol>
		<a href="/group" class="mt-3 inline-flex rounded-full bg-mist px-4 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">Open queue</a>
	{:else}
		<ol class="space-y-1">
			{#each upcoming as { it, i } (it.key)}
				<li class="group flex items-center gap-1 rounded-2xl p-1.5 transition-colors hover:bg-white/80">
					<button class="flex min-w-0 flex-1 items-center gap-3 rounded-xl text-left" onclick={() => playback.jump(i)} aria-label="Play {it.track.title}">
						<Cover id={it.track.cover_id} size={96} class="h-11 w-11 shrink-0 shadow-pink" />
						<span class="min-w-0 flex-1">
							<span class="block truncate font-semibold">{it.track.title}</span>
							<span class="block truncate text-xs text-muted">{it.track.artist}</span>
						</span>
					</button>
					<button onclick={() => playback.remove(i)} aria-label="Remove {it.track.title} from queue" class="rounded-full p-2 text-muted transition-colors hover:bg-tint hover:text-sea"><Icon name="close" size={18} /></button>
				</li>
			{:else}
				<li class="py-6 text-center text-sm text-muted">Nothing up next.</li>
			{/each}
		</ol>
		<a href="/queue" class="mt-3 inline-flex rounded-full bg-mist px-4 py-2 text-sm font-semibold text-pink-text transition-colors hover:bg-tint">Open queue</a>
	{/if}
{/snippet}

{#snippet controls()}
	{#if t}
		<div class="mx-auto w-full max-w-xl shrink-0">
			<div class="mt-5 flex items-center gap-3">
				<div class="min-w-0 flex-1">
					<div class="truncate text-2xl font-black tracking-[-0.03em] lg:text-3xl">{t.title}</div>
					<a href="/artist/{t.artist_id}" class="block truncate font-semibold text-pink-text hover:text-sea">{t.artist}</a>
				</div>
				{#if !group.guest && t.id && t.title !== 'Loading…'}<Stars trackId={t.id} />{/if}
				<button onclick={toggleLyrics} aria-label="Lyrics" aria-pressed={lyricsShown} disabled={!lyrics} class="rounded-full p-2 transition-colors disabled:opacity-30 {lyricsShown ? 'bg-primary text-white' : 'text-ink hover:bg-white/70'}"><Icon name="lyrics" /></button>
			</div>

			<WaveSeek seed={t.id} pos={playback.pos} duration={t.duration_ms} onseek={(ms) => playback.seek(ms)} class="mt-4" />
			{#if playback.error}<p class="mt-1 text-sm font-semibold text-bad" role="alert">{playback.error}</p>{/if}

			<div class="mt-3 flex items-center justify-between">
				<button onclick={() => playback.toggleShuffle()} aria-label="Shuffle" aria-pressed={playback.shuffle} class="rounded-full p-2.5 transition-colors {playback.shuffle ? 'bg-tint text-sea' : 'text-muted hover:bg-white/70'}"><Icon name="shuffle" /></button>
				<button onclick={() => playback.prev()} aria-label="Previous track" class="rounded-full p-2 transition-colors hover:bg-white/70"><Icon name="prev" size={36} /></button>
				<button onclick={() => playback.toggle()} aria-label={playback.isPlaying ? 'Pause' : 'Play'} class="play rounded-full bg-primary p-5 text-white shadow-pink-lg transition-[background-color,transform] hover:bg-sea active:scale-95"><Icon name={playback.isPlaying ? 'pause' : 'play'} size={36} /></button>
				<button onclick={() => playback.next()} aria-label="Next track" class="rounded-full p-2 transition-colors hover:bg-white/70"><Icon name="next" size={36} /></button>
				<button onclick={() => playback.cycleRepeat()} aria-label="Repeat: {playback.q.repeat}" class="relative rounded-full p-2.5 transition-colors {playback.q.repeat === 'off' ? 'text-muted hover:bg-white/70' : 'bg-tint text-sea'}">
					<Icon name="repeat" />{#if playback.q.repeat === 'one'}<span class="absolute top-0.5 right-0.5 grid h-4 w-4 place-items-center rounded-full bg-primary text-[10px] font-bold text-white">1</span>{/if}
				</button>
			</div>
			<div class="mt-3 flex items-center justify-between">
				{#if isTauri}<button onclick={() => (ui.devicePicker = true)} aria-label="Devices" class="flex items-center gap-1 rounded-full p-2 text-sm transition-colors hover:bg-white/70 {playback.remote && !group.active ? 'text-primary' : 'text-muted'}"><Icon name="devices" size={20} /></button>{:else}<span></span>{/if}
				{#if group.active}
					<div class="flex rounded-full bg-white/60 px-1" role="group" aria-label="Reactions">
						{#each REACTIONS as e (e)}<button onclick={() => group.act({ type: 'group_react', emoji: e })} class="rounded-full p-1.5 text-xl transition-transform hover:scale-110" aria-label="React {e}">{e}</button>{/each}
					</div>
				{/if}
				{#if !group.guest}<button onclick={() => share('track', t.id)} aria-label="Share {t.title}" class="rounded-full p-2 text-muted transition-colors hover:bg-white/70 hover:text-sea"><Icon name="share" size={20} /></button>{/if}
			</div>
		</div>
	{/if}
{/snippet}

<style>
	.sheet {
		visibility: hidden;
		transition:
			transform 0.45s cubic-bezier(0.22, 1, 0.36, 1),
			visibility 0s linear 0.45s;
		will-change: transform;
	}
	.sheet.shown {
		visibility: visible;
		transition:
			transform 0.45s cubic-bezier(0.22, 1, 0.36, 1),
			visibility 0s linear 0s;
	}
	.sheet.dragging {
		transition: none;
	}
	.float {
		animation: float-up 2.6s ease-out forwards;
	}
	@keyframes float-up {
		from { transform: translateY(0) scale(0.8); opacity: 1; }
		to { transform: translateY(-220px) scale(1.5); opacity: 0; }
	}
	@media (prefers-reduced-motion: reduce) {
		.sheet,
		.sheet.shown {
			transition: visibility 0s;
		}
		.float { animation: none; opacity: 0.8; }
		.glow { transition: none; }
	}
</style>
