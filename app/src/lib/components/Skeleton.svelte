<script lang="ts">
	// Loading placeholders shaped like what is coming: a shelf of tiles, list rows, a hero or a grid.
	let { kind = 'rows', count = 6, class: cls = '' }: { kind?: 'shelf' | 'rows' | 'hero' | 'grid'; count?: number; class?: string } = $props();
</script>

<div class={cls} aria-busy="true" aria-label="Loading">
	{#if kind === 'hero'}
		<div class="flex flex-col items-center gap-6 desk:flex-row desk:items-end">
			<div class="skeleton aspect-square w-[200px] rounded-art-hero desk:w-[232px]"></div>
			<div class="flex w-full flex-col items-center gap-3 desk:items-start">
				<div class="skeleton h-3 w-20 rounded-full"></div>
				<div class="skeleton h-10 w-3/4 max-w-md rounded-md"></div>
				<div class="skeleton h-3 w-40 rounded-full"></div>
			</div>
		</div>
	{:else if kind === 'shelf'}
		<div class="skeleton mb-4 h-5 w-48 rounded-full"></div>
		<div class="flex gap-4 overflow-hidden">
			{#each { length: count } as _, i (i)}
				<div class="w-[140px] shrink-0 desk:w-[168px]">
					<div class="skeleton aspect-square rounded-art"></div>
					<div class="skeleton mt-3 h-3 w-4/5 rounded-full"></div>
					<div class="skeleton mt-2 h-3 w-1/2 rounded-full"></div>
				</div>
			{/each}
		</div>
	{:else if kind === 'grid'}
		<div class="grid grid-cols-[repeat(auto-fill,minmax(140px,1fr))] gap-4 desk:grid-cols-[repeat(auto-fill,minmax(168px,1fr))]">
			{#each { length: count } as _, i (i)}
				<div>
					<div class="skeleton aspect-square rounded-art"></div>
					<div class="skeleton mt-3 h-3 w-4/5 rounded-full"></div>
				</div>
			{/each}
		</div>
	{:else}
		<div class="flex flex-col gap-1">
			{#each { length: count } as _, i (i)}
				<div class="flex h-14 items-center gap-3 px-2">
					<div class="skeleton h-11 w-11 shrink-0 rounded-art-sm"></div>
					<div class="flex-1">
						<div class="skeleton h-3 rounded-full" style="width: {60 - (i % 3) * 12}%"></div>
						<div class="skeleton mt-2 h-3 w-1/4 rounded-full"></div>
					</div>
				</div>
			{/each}
		</div>
	{/if}
</div>
