<script lang="ts">
	// Settings → About & account: what this is, log out.
	import { api } from '$lib/api';
	import { playback } from '$lib/playback.svelte';
	import Icon from '../Icon.svelte';
	import Section from './Section.svelte';

	async function logout() {
		if (playback.playing) await playback.toggle().catch(() => {});
		await api.logout().catch(() => {});
		localStorage.removeItem('mesic.resume');
		location.href = '/login';
	}
</script>

<Section title="About">
	<div class="flex items-center gap-4 px-5 py-4">
		<svg class="h-12 w-12 shrink-0 text-primary" viewBox="0 0 64 64" aria-hidden="true"><rect width="64" height="64" rx="16" fill="currentColor" /><rect x="15" y="22" width="8" height="24" rx="4" fill="#fff" /><rect x="28" y="12" width="8" height="40" rx="4" fill="#fff" /><rect x="41" y="25" width="8" height="15" rx="4" class="fill-peach" /></svg>
		<div><p class="font-bold">Mesic web player</p><p class="text-sm text-muted">Downloads, group sessions and Connect are in the Mesic app.</p></div>
	</div>
</Section>

<Section title="Account">
	<button onclick={logout} class="flex w-full items-center gap-3 rounded-card px-5 py-4 text-left font-bold text-bad transition-colors hover:bg-bad-soft">
		<span class="grid h-10 w-10 shrink-0 place-items-center rounded-2xl bg-bad-soft"><Icon name="logout" size={22} /></span>Log out
	</button>
</Section>
