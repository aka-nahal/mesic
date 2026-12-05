<script lang="ts">
	// Settings → Friends & privacy: sharing what you play, autoplay, your listening stats.
	import { persistSettings, settings } from '$lib/settings.svelte';
	import { privacy, setPrivacy } from '$lib/social';
	import { toastError } from '$lib/toast.svelte';
	import Icon from '../Icon.svelte';
	import Row from './Row.svelte';
	import Section from './Section.svelte';

	let shareActivity = $state<boolean | null>(null);
	$effect(() => {
		privacy().then((p) => (shareActivity = p.share_activity)).catch(() => {});
	});
	async function toggleShare(on: boolean) {
		shareActivity = on;
		try {
			shareActivity = (await setPrivacy({ share_activity: on })).share_activity;
		} catch (e) {
			shareActivity = !on;
			toastError(e);
		}
	}
	const links = [
		{ href: '/friends', icon: 'friends', label: 'Friends', text: "See what people on this server are playing" },
		{ href: '/history', icon: 'history', label: 'History', text: 'Everything you played, newest first' },
		{ href: '/wrapped', icon: 'chart', label: 'Wrapped', text: 'Your top artists, songs and minutes' }
	] as const;
</script>

<Section title="Sharing">
	{#if shareActivity !== null}
		<Row label="Share what I'm playing" hint="Friends on this server see it in Friend activity" for="set-share">
			<input id="set-share" type="checkbox" role="switch" class="switch" checked={shareActivity} onchange={(e) => toggleShare(e.currentTarget.checked)} />
		</Row>
	{:else}
		<p class="px-5 py-4 text-sm text-muted">Loading…</p>
	{/if}
</Section>

<Section title="Discovery">
	<Row label="Autoplay" hint="Keep playing similar songs when the queue ends" for="set-autoplay">
		<input id="set-autoplay" type="checkbox" role="switch" class="switch" checked={settings.autoplay} onchange={(e) => { settings.autoplay = e.currentTarget.checked; settings.autoplaySet = true; persistSettings(); }} />
	</Row>
</Section>

<Section title="Your listening">
	{#each links as l (l.href)}
		<a href={l.href} class="flex items-center gap-3 px-5 py-4 transition-colors hover:bg-frost">
			<span class="grid h-10 w-10 shrink-0 place-items-center rounded-2xl bg-tint text-sea"><Icon name={l.icon} size={22} /></span>
			<span class="min-w-0 flex-1"><span class="block font-bold">{l.label}</span><span class="block text-sm text-muted">{l.text}</span></span>
			<Icon name="chevron" class="text-pink-text" />
		</a>
	{/each}
</Section>
