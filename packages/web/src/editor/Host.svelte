<svelte:options css="injected" />

<script lang="ts">
  import Button from "./Button.svelte";
  import Capturing from "./Capturing.svelte";
  import Editor from "./Editor.svelte";
  import type { Engine } from "./engine.ts";
  import Hold from "./Hold.svelte";
  import Pill from "./Pill.svelte";

  let { engine }: { engine: Engine } = $props();

  // The engine is not reactive by itself, so it reports each change and this reads it again.
  let version = $state(0);
  // svelte-ignore state_referenced_locally
  engine.onchange = () => (version += 1);
  const shown = $derived.by(() => {
    void version;
    return {
      pill: engine.pill,
      holding: engine.holding,
      remaining: engine.remaining,
      capturing: engine.capturing,
      screen: engine.screen,
    };
  });
</script>

{#if engine.options.button && !shown.screen}
  <Button onpress={() => void engine.present()} />
{/if}
{#if shown.pill}
  <Pill remaining={shown.remaining} onpress={() => void engine.present()} />
{/if}
{#if shown.capturing}
  <Capturing point={shown.capturing.at} />
{:else if shown.holding}
  <Hold />
{/if}
{#if shown.screen}
  {#key shown.screen}
    <Editor {engine} screen={shown.screen} />
  {/key}
{/if}

<style>
  /* The frosted capsule that the pill, the hold, and the capture notice share. */
  :global(.frosted) {
    border: 1px solid rgb(255 255 255 / 0.35);
    border-radius: 999px;
    background: rgb(40 40 44 / 0.72);
    backdrop-filter: blur(18px) saturate(1.6);
    -webkit-backdrop-filter: blur(18px) saturate(1.6);
    box-shadow: 0 8px 28px rgb(0 0 0 / 0.28);
    color: white;
    font:
      600 15px/1 system-ui,
      sans-serif;
  }
</style>
