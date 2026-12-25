<svelte:options css="injected" />

<script lang="ts">
  let { remaining, onpress }: { remaining: number | undefined; onpress: () => void } = $props();
</script>

<!-- A click must not take focus from the field the user was typing in. -->
<button
  class="pill frosted"
  type="button"
  onmousedown={(event) => event.preventDefault()}
  onclick={onpress}
>
  <svg viewBox="0 0 256 256" aria-hidden="true">
    <path d="M40 56h120l24 24v64H96l-32 28v-28H40z" />
    <path d="M112 172v20h64l32 28v-28h20v-88l-16-16" />
  </svg>
  {remaining === undefined ? "Add Feedback" : `Feedback in ${remaining}`}
</button>

<style>
  .pill {
    position: fixed;
    top: max(10px, env(safe-area-inset-top));
    left: 50%;
    z-index: 2147483647;
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 10px 18px 10px 14px;
    /* The pill keeps its width while a countdown's digit changes. */
    font-variant-numeric: tabular-nums;
    cursor: pointer;
    translate: -50% 0;
    animation: drop 0.35s cubic-bezier(0.2, 0.9, 0.3, 1.2);
  }

  svg {
    width: 22px;
    height: 22px;
    fill: none;
    stroke: currentColor;
    stroke-width: 16;
    stroke-linejoin: round;
  }

  @keyframes drop {
    from {
      opacity: 0;
      scale: 0.5 0.6;
      translate: -50% -24px;
    }
  }

  @media (prefers-reduced-motion: reduce) {
    .pill {
      animation: none;
    }
  }
</style>
