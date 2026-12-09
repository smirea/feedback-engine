<svelte:options css="injected" />

<script lang="ts">
  import type { Point } from "../core/index.ts";

  let { point }: { point: Point | undefined } = $props();
</script>

<!-- Only transform and opacity animate: the browser runs those off the main thread, which the capture keeps busy. -->
<div class="bar" aria-hidden="true"></div>
<div class="notice" role="status">Capturing…</div>
{#if point}
  <div class="ripple" style="left:{point.x}px; top:{point.y}px" aria-hidden="true">
    <span></span>
    <span></span>
  </div>
{/if}

<style>
  .bar,
  .notice,
  .ripple {
    position: fixed;
    z-index: 2147483647;
    pointer-events: none;
  }

  .bar {
    inset: 0 0 auto;
    height: 3px;
    overflow: hidden;
  }

  .bar::before {
    content: "";
    position: absolute;
    inset: 0;
    width: 40%;
    background: linear-gradient(90deg, transparent, rgb(10 132 255), rgb(100 210 255), transparent);
    animation: sweep 1s ease-in-out infinite;
  }

  .notice {
    top: max(10px, env(safe-area-inset-top));
    left: 50%;
    padding: 10px 16px;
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
    transform: translateX(-50%);
    animation: appear 0.2s ease-out both;
  }

  .ripple span {
    position: absolute;
    width: 160px;
    height: 160px;
    margin: -80px;
    border: 2px solid rgb(10 132 255);
    border-radius: 50%;
    background: rgb(10 132 255 / 0.15);
    animation: ripple 1s ease-out infinite backwards;
  }

  .ripple span + span {
    animation-delay: 0.5s;
  }

  @keyframes sweep {
    from {
      transform: translateX(-100%);
    }
    to {
      transform: translateX(250%);
    }
  }

  @keyframes appear {
    from {
      opacity: 0;
      transform: translateX(-50%) translateY(-8px);
    }
  }

  @keyframes ripple {
    from {
      opacity: 1;
      transform: scale(0);
    }
    to {
      opacity: 0;
      transform: scale(1);
    }
  }

  @media (prefers-reduced-motion: reduce) {
    .bar::before,
    .notice,
    .ripple span {
      animation: none;
    }

    .bar::before {
      width: 100%;
    }

    .ripple span {
      scale: 0.25;
    }
  }
</style>
