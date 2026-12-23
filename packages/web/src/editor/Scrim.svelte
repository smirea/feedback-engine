<svelte:options css="injected" />

<script lang="ts">
  import type { Snippet } from "svelte";

  let { onclose, children }: { onclose?: () => void; children: Snippet } = $props();
</script>

<!-- Dims the editor behind a `.sheet`: at the bottom of a phone, and in the middle of anything wider. -->
<div
  class="scrim"
  role="presentation"
  onclick={(event) => event.target === event.currentTarget && onclose?.()}
>
  {@render children()}
</div>

<style>
  /* The editor sets the variables while a keyboard is up, so a sheet stays in the part above it. */
  .scrim {
    position: absolute;
    top: var(--shown-top, 0);
    right: 0;
    left: 0;
    z-index: 5;
    display: grid;
    place-items: end center;
    height: var(--shown-height, 100%);
    background: rgb(0 0 0 / 0.55);
    animation: appear 0.15s ease-out;
  }

  .scrim > :global(.sheet) {
    width: min(100%, 440px);
    max-height: 85%;
    border-radius: 18px 18px 0 0;
    box-sizing: border-box;
    background: #1f1f1f;
    overflow: auto;
    animation: rise 0.2s cubic-bezier(0.2, 0.9, 0.3, 1);
  }

  @media (min-width: 600px) {
    .scrim {
      place-items: center;
    }

    .scrim > :global(.sheet) {
      border: 1px solid rgb(255 255 255 / 0.08);
      border-radius: 18px;
      box-shadow: 0 24px 80px rgb(0 0 0 / 0.5);
    }
  }

  @keyframes appear {
    from {
      opacity: 0;
    }
  }

  @keyframes rise {
    from {
      translate: 0 16px;
    }
  }

  @media (prefers-reduced-motion: reduce) {
    .scrim,
    .scrim > :global(.sheet) {
      animation: none;
    }
  }
</style>
