<script lang="ts">
	// Settings → About & account: what this is, keyboard shortcuts, log out.
	import { api } from '$lib/api';
	import { isMobile } from '$lib/platform';
	import { playback } from '$lib/playback.svelte';
	import Icon from '../Icon.svelte';
	import Logo from '../Logo.svelte';
	import Section from './Section.svelte';
	import Shortcuts from './Shortcuts.svelte';

	let busy = $state(false);
	async function logout() {
		busy = true;
		if (playback.playing) await playback.toggle().catch(() => {});
		await api.logout().catch(() => {});
		localStorage.removeItem('mesic.resume');
		location.href = '/login';
	}
</script>

<Section title="About">
	<div class="about flex items-center gap-5 px-5 py-6">
		<span class="grid h-16 w-16 shrink-0 place-items-center rounded-lg bg-high"><Logo size={36} /></span>
		<div class="min-w-0">
			<p class="text-title-lg">Mesic web player</p>
			<p class="mt-1 text-body text-fg-2">Downloads, group sessions and Connect are in the Mesic app.</p>
		</div>
	</div>
</Section>

{#if !isMobile}
	<Section title="Keyboard shortcuts">
		<div class="px-5 py-4"><Shortcuts /></div>
	</Section>
{/if}

<Section title="Account">
	<div class="flex flex-wrap items-center gap-4 px-5 py-4">
		<p class="min-w-0 flex-1 text-body-sm text-fg-2">Logging out stops the music and forgets where you were on this device.</p>
		<button type="button" onclick={logout} disabled={busy} class="btn btn-danger"><Icon name="logout" size={20} />Log out</button>
	</div>
</Section>

<style>
	.about {
		background:
			radial-gradient(120% 140% at 0% 0%, color-mix(in srgb, var(--m-accent) 14%, transparent), transparent 60%),
			var(--m-surface);
	}
</style>
