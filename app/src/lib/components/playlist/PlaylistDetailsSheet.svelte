<script lang="ts">
	// Edit details (owner only): cover image, name, description and the collaborative switch.
	// Save sends the details, then the cover, then refreshes every place that shows the playlist.
	import { onDestroy, untrack } from 'svelte';
	import { api } from '$lib/api';
	import { library } from '$lib/library.svelte';
	import { checkCover, checkDetails, COVER_ACCEPT, COVER_HINT, charCount, formOf, MAX_DESCRIPTION, saveDetails, saveError, type CoverChange, type DetailsForm } from '$lib/playlists';
	import { forgetImage } from '$lib/rest';
	import { toast } from '$lib/toast.svelte';
	import type { Playlist } from '$lib/types';
	import { ui } from '$lib/ui.svelte';
	import Icon from '../Icon.svelte';
	import PlaylistCover from '../PlaylistCover.svelte';
	import Sheet from '../Sheet.svelte';

	let {
		playlist,
		open,
		onclose,
		onsaved,
		bust = 0
	}: {
		playlist: Playlist;
		open: boolean;
		onclose: () => void;
		/** After a successful save; `coverChanged` asks the page to load the cover again. */
		onsaved: (r: { coverChanged: boolean }) => void;
		bust?: number;
	} = $props();

	let form = $state<DetailsForm>({ name: '', description: '', collaborative: false });
	let cover = $state<CoverChange>({ kind: 'keep' });
	let preview = $state<string | null>(null);
	let coverError = $state('');
	let error = $state('');
	let touched = $state(false);
	let busy = $state(false);
	let dragging = $state(false);
	let fileInput = $state<HTMLInputElement>();

	// Fresh form every time the sheet opens.
	$effect(() => {
		if (!open) return;
		const p = playlist;
		untrack(() => {
			form = formOf(p);
			cover = { kind: 'keep' };
			setPreview(null);
			coverError = error = '';
			touched = busy = false;
		});
	});
	onDestroy(() => setPreview(null));

	function setPreview(url: string | null) {
		if (preview) URL.revokeObjectURL(preview);
		preview = url;
	}

	const errors = $derived(checkDetails(form));
	const count = $derived(charCount(form.description));
	const smart = $derived(!!playlist.smart_rules);
	const hasCustom = $derived(cover.kind === 'set' || (cover.kind === 'keep' && !!playlist.cover_id));

	function pick(file: File | undefined | null) {
		if (!file) return;
		const why = checkCover(file);
		if (why) {
			coverError = why;
			return;
		}
		coverError = '';
		cover = { kind: 'set', file };
		setPreview(URL.createObjectURL(file));
	}
	function removeCover() {
		cover = { kind: 'remove' };
		coverError = '';
		setPreview(null);
	}
	function onDrop(e: DragEvent) {
		e.preventDefault();
		dragging = false;
		pick(e.dataTransfer?.files?.[0]);
	}

	async function save(e?: SubmitEvent) {
		e?.preventDefault();
		touched = true;
		if (errors.name || errors.description || busy) return;
		busy = true;
		error = '';
		try {
			const r = await saveDetails(playlist, form, cover, {
				updatePlaylist: api.updatePlaylist,
				setPlaylistCover: api.setPlaylistCover,
				removePlaylistCover: api.removePlaylistCover,
				forgetCover: (id) => forgetImage(`playlists/${id}/cover`),
				refresh: library.refreshPlaylists
			});
			if (r.changed) toast('Playlist updated', 'success');
			onsaved({ coverChanged: r.coverChanged });
			onclose();
		} catch (err) {
			error = saveError(err);
		} finally {
			busy = false;
		}
	}
</script>

<Sheet {open} {onclose} title="Edit details" width="md">
	<form id="pl-details" onsubmit={save} class="px-6" novalidate>
		<div class="flex gap-5 {ui.wide ? 'flex-row items-start' : 'flex-col items-center'}">
			<!-- Cover: click or drop an image -->
			<div class="flex shrink-0 flex-col items-center gap-2">
				<button
					type="button"
					onclick={() => fileInput?.click()}
					ondragover={(e) => {
						e.preventDefault();
						dragging = true;
					}}
					ondragleave={() => (dragging = false)}
					ondrop={onDrop}
					aria-label="Choose cover image"
					aria-describedby="pl-cover-hint"
					class="group relative h-40 w-40 overflow-hidden rounded-art shadow-card outline-offset-4 {dragging ? 'ring-2 ring-accent' : ''}"
				>
					{#if preview}
						<img src={preview} alt="" class="h-full w-full object-cover" />
					{:else if cover.kind === 'remove'}
						<div class="grid h-full w-full place-items-center" style="background: var(--grad-signature)">
							<span class="flex flex-col items-center gap-1 px-3 text-center text-caption font-semibold text-white/90"><Icon name="grid" size={28} />Mosaic of the songs</span>
						</div>
					{:else}
						<PlaylistCover {playlist} {bust} radius="none" class="h-full w-full" />
					{/if}
					<span class="absolute inset-0 flex flex-col items-center justify-center gap-1.5 bg-black/55 text-label text-white opacity-0 transition-opacity duration-150 group-hover:opacity-100 group-focus-visible:opacity-100 {dragging ? 'opacity-100' : ''}">
						<Icon name="edit" size={26} />{dragging ? 'Drop to use' : 'Choose image'}
					</span>
				</button>
				<input bind:this={fileInput} type="file" accept={COVER_ACCEPT} class="sr-only" tabindex="-1" aria-hidden="true" onchange={(e) => { pick(e.currentTarget.files?.[0]); e.currentTarget.value = ''; }} />
				<div class="flex w-40 flex-col items-stretch gap-1">
					<button type="button" class="btn btn-secondary h-8 px-3 text-[13px]" onclick={() => fileInput?.click()}><Icon name="image" size={16} />Choose image</button>
					{#if hasCustom}
						<button type="button" class="btn btn-danger h-8 px-2 text-[13px]" onclick={removeCover}>Remove custom cover</button>
					{/if}
				</div>
			</div>

			<div class="flex w-full min-w-0 flex-1 flex-col gap-4">
				<div>
					<label for="pl-name" class="mb-1.5 block text-label text-fg-2">Name</label>
					<input id="pl-name" class="field w-full {touched && errors.name ? 'field-error' : ''}" bind:value={form.name} required autocomplete="off" aria-invalid={touched && !!errors.name} aria-describedby={touched && errors.name ? 'pl-name-err' : undefined} />
					{#if touched && errors.name}<p id="pl-name-err" class="mt-1.5 text-caption text-bad">{errors.name}</p>{/if}
				</div>
				<div>
					<div class="mb-1.5 flex items-baseline justify-between">
						<label for="pl-desc" class="text-label text-fg-2">Description</label>
						<span class="numeric {count > MAX_DESCRIPTION ? 'text-bad' : count > MAX_DESCRIPTION - 30 ? 'text-warn' : 'text-fg-3'}" aria-live="polite">{count} / {MAX_DESCRIPTION}</span>
					</div>
					<textarea id="pl-desc" class="field min-h-32 w-full resize-y {errors.description ? 'field-error' : ''}" bind:value={form.description} placeholder="Add an optional description" rows="5" aria-invalid={!!errors.description} aria-describedby={errors.description ? 'pl-desc-err' : undefined}></textarea>
					{#if errors.description}<p id="pl-desc-err" class="mt-1.5 text-caption text-bad">{errors.description}</p>{/if}
				</div>
			</div>
		</div>
		{#if !smart}
			<label class="mt-5 flex cursor-pointer items-center gap-4 rounded-md bg-fg/5 px-4 py-3">
				<span class="min-w-0 flex-1">
					<span class="block text-body-strong">Collaborative</span>
					<span class="block text-body-sm text-fg-2">People you add can add, remove and reorder songs.</span>
				</span>
				<input type="checkbox" role="switch" class="switch" bind:checked={form.collaborative} />
			</label>
		{/if}
		<p id="pl-cover-hint" class="mt-4 text-caption {coverError ? 'text-bad' : 'text-fg-3'}" role={coverError ? 'alert' : undefined}>{coverError || COVER_HINT}</p>
		{#if error}
			<p class="mt-3 flex items-start gap-2 rounded-md bg-bad/12 px-3 py-2.5 text-body-sm text-bad" role="alert"><Icon name="error" size={18} class="mt-px shrink-0" />{error}</p>
		{/if}
	</form>
	{#snippet footer()}
		<div class="flex justify-end gap-2">
			<button type="button" class="btn btn-secondary" onclick={onclose}>Cancel</button>
			<button type="submit" form="pl-details" class="btn btn-primary min-w-24" disabled={busy}>
				{#if busy}<span class="h-4 w-4 animate-spin rounded-full border-2 border-on-accent/40 border-t-on-accent" aria-hidden="true"></span>Saving{:else}Save{/if}
			</button>
		</div>
	{/snippet}
</Sheet>
