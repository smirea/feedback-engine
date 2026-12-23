<svelte:options css="injected" />

<script lang="ts">
  import type { Snippet } from "svelte";
  import Scrim from "./Scrim.svelte";

  let {
    label,
    onsubmit,
    header,
    children,
  }: { label: string; onsubmit: () => void; header: Snippet; children: Snippet } = $props();
</script>

<Scrim>
  <form
    class="sheet"
    aria-label={label}
    novalidate
    onsubmit={(event) => {
      event.preventDefault();
      onsubmit();
    }}
  >
    <header>{@render header()}</header>
    <div class="scroll">{@render children()}</div>
  </form>
</Scrim>

<!-- The shared styles reach into content another component scopes, and `:where` keeps them below that component's own. -->
<style>
  .sheet {
    display: flex;
    flex-direction: column;
  }

  header {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 14px 16px 8px;
  }

  header :global(h2) {
    flex: 1;
    margin: 0;
    font-size: 16px;
    text-align: center;
  }

  .scroll {
    display: grid;
    grid-auto-rows: max-content;
    gap: 8px;
    min-height: 0;
    padding: 8px 16px max(16px, env(safe-area-inset-bottom));
    overflow: auto;
  }

  :where(.sheet) :global(:is(button, input)) {
    color: inherit;
    font: inherit;
  }

  :where(.sheet) :global(button) {
    border: 0;
    background: none;
    cursor: pointer;
  }

  :where(.sheet) :global(button:disabled) {
    cursor: default;
    opacity: 0.5;
  }

  :where(.sheet) :global(.link) {
    color: #0a84ff;
  }

  :where(.sheet) :global(.caption) {
    color: #aeaeb2;
    font-size: 12px;
    font-weight: 600;
    text-transform: uppercase;
  }

  :where(.sheet) :global(label:has(> .caption)) {
    display: grid;
    gap: 6px;
    margin-bottom: 8px;
  }

  :where(.sheet) :global(:is(input:not([type]), input[type="url"])) {
    border: 0;
    border-radius: 10px;
    padding: 10px 12px;
    background: #2e2e30;
    /* iOS zooms into a field with smaller text, and stays zoomed. */
    font-size: 16px;
  }
</style>
