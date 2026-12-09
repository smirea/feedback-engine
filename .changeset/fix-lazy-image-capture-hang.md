---
"@stefan.inc/feedback-engine": patch
---

Stop web captures from stalling 30 seconds on offscreen `loading="lazy"` images and `<video preload="none">` elements, cap asset fetch timeouts at 3 seconds, embed only loaded `@font-face` subsets (cached across layers and captures), and skip `<head>`, sandbox iframes, safe `display: none` subtrees, and non-visual CSS properties.
