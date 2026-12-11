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
		{ href: '/friends', icon: 'friends', label: 'Friends', text: 'See what people on this server are playing' },
		{ href: '/history', icon: 'history', label: 'History', text: 'Everything you played, newest first' },
		{ href: '/wrapped', icon: 'chart', label: 'Wrapped', text: 'Your top artists, songs and minutes' }
	] as const;
</script>

<Section title="Sharing">
	<Row label="Share what I'm playing" hint="Friends on this server see it in Friend activity" for="set-share" icon="friends">
		{#if shareActivity !== null}
			<input id="set-share" type="checkbox" role="switch" class="switch" checked={shareActivity} onchange={(e) => toggleShare(e.currentTarget.checked)} />
		{:else}
			<span class="skeleton h-[26px] w-11 rounded-full" aria-label="Loading"></span>
		{/if}
	</Row>
</Section>

<Section title="Discovery">
	<Row label="Autoplay" hint="Keep playing similar songs when the queue ends" for="set-autoplay" icon="radio">
		<input id="set-autoplay" type="checkbox" role="switch" class="switch" checked={settings.autoplay} onchange={(e) => { settings.autoplay = e.currentTarget.checked; settings.autoplaySet = true; persistSettings(); }} />
	</Row>
</Section>

<Section title="Your listening">
	{#each links as l (l.href)}
		<a href={l.href} class="group flex items-center gap-4 px-5 py-4 transition-colors hover:bg-fg/4">
			<span class="grid h-10 w-10 shrink-0 place-items-center rounded-sm bg-accent-soft text-accent-strong" aria-hidden="true"><Icon name={l.icon} size={22} /></span>
			<span class="min-w-0 flex-1"><span class="block text-body-strong">{l.label}</span><span class="mt-0.5 block text-body-sm text-fg-2">{l.text}</span></span>
			<Icon name="chevron" size={20} class="shrink-0 text-fg-3 transition-transform group-hover:translate-x-0.5" />
		</a>
	{/each}
</Section>
