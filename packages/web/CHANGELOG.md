# @stefan.inc/feedback-engine

## 1.17.4

### Patch Changes

- f54779b: Opening the editor no longer freezes an app whose components hold large collections. Only the ten elements that a report shows are read.

## 1.17.3

### Patch Changes

- 4e11f2a: The editor opens at the right size on iOS Safari while the app's own keyboard is up or the page is zoomed into a field, and the report's `visible` and `Display` give the window's size then. Send stays in view above a keyboard while typing `@` or a long text. Pinned destinations that do not fit beside Share move into its menu. A zoomed screenshot keeps its horizontal position when the window changes size, and picking a drawing from the list scrolls to it. The Share menu stays on screen beside several pinned destinations, and a long draft leaves part of the screenshot to pick from.

## 1.17.2

### Patch Changes

- af15900: The editor uses the whole window at every size. The screenshot is as large as the window allows, with the items in a column beside it on wide windows, an unfolded iPhone Duo, and phones in landscape, and the feedback field under it. The layout settles on the right size after a device folds, unfolds, or rotates. While an on-screen keyboard is open, the header, the field, and the selected element stay in view, and iOS Safari no longer zooms into the field. The selection reads like a breadcrumb, long names stay on one line, and buttons, menus, and sheets have clearer icons, hover states, and spacing.

## 1.17.1

### Patch Changes

- a0b877e: The `feedback-accessibility` skill explains labels and roles by what they do for a tap. It no longer asks an app for screen reader support beyond what a capture reads.

## 1.17.0

### Minor Changes

- 26e0917: Text can reference a drawing: after typing `@`, pick **Draw** and the first stroke inserts a token such as `@2_Drawing`, with its own number and color, that later strokes extend. The JSON export lists it under `references` with `target: 0` and its `strokes`, and the image export draws it with its `@N` tag. An item with a drawing can now be added without any text, so its `text` may be empty.

## 1.16.0

### Minor Changes

- c8e9047: Add freehand drawing mode to the feedback editor, toggled from the pen button on the right of the feedback input. Drawings work standalone or combined with selected components and `@` references, support stroke undo, and appear in both `feedback.png` and `feedback.json`. In `@stefan.inc/feedback-engine/core`, `FeedbackItem` now carries `number` and `strokes`, and Screen-level items each take their own slot.

## 1.15.1

### Patch Changes

- 331d981: Stop web captures from stalling 30 seconds on offscreen `loading="lazy"` images and `<video preload="none">` elements, cap asset fetch timeouts at 3 seconds, embed only loaded `@font-face` subsets (cached across layers and captures), and skip `<head>`, sandbox iframes, safe `display: none` subtrees, and non-visual CSS properties.

## 1.15.0

### Minor Changes

- e7cbd73: While the web capture runs, a bar animates across the top with a Capturing notice, and a ripple grows from where the user pointed, so a slow capture on a large page no longer looks like nothing happened.

## 1.14.1

### Patch Changes

- 18fd9b7: The web capture copies each element with only the styles it needs: no custom properties, and a parent's styles repeated on a child only when they inherit. The copy of a 5,000-element page went from 38 MB to 15 MB and opens the editor about twice as fast in Chrome and Safari, with the same pixels.

## 1.14.0

### Minor Changes

- 4dc3414: ProcrastiMate posts go to one place: `procrastimate: { project, section }` names the project and section every post goes to, and the `/feedback` popup shows them instead of a picker. `projects` is deprecated: an app that passes only it posts to its first name. A project shared with the poster to edit works as before.
- 7c67b81: The editor can remove feedback items: an x in the feedback field removes the item being edited, or clears a new item's text, and each item in the list under the field has an x that removes it.

### Patch Changes

- cca1f2a: The image export now crops a wide screen at the sides to the flagged and referenced components, with some context beside them, cutting at component edges where it can, so a note on a sidebar no longer ships the whole desktop page. Screens up to 480 points wide are never cropped.

## 1.13.0

### Minor Changes

- e3f5023: `procrastimate.section` opens ProcrastiMate's picker on a section of `project`, so several apps can share one project with a section each. ProcrastiMate creates the section on the first post when the project lacks it.

## 1.12.0

### Minor Changes

- 5f045ee: `setupFeedbackEngine({ files, metadata })`: `files` adds the app's own files, each made by its own `data` function when the capture is taken, to every export but the image: the Data export, Image + Data, ProcrastiMate (any size, uploaded in parts past 16 MB), and webhooks (one `file` part each). `metadata` adds `label: value` lines under the image's title, which are also the first `environment` entries after `App`. The Share menu now lists the destinations that have no button beside it first, then Image, Data (`feedback.json`, or a ZIP with the app's files) and Image + Data (always a ZIP), then New Webhook; pinned destinations no longer repeat in the menu. ZIPs deflate what shrinks. The environment no longer records the locale.

## 1.11.0

### Minor Changes

- eccb0de: A ProcrastiMate post now carries a `titleSuggestion` with the feedback items, and ProcrastiMate's server renames an untouched `<screen> Feedback: N changes` task to a short summary, such as `3 Groceries Feedback: bigger titles, remove the share button`, a second after it is created. Posting never waits for it. `taskTitleInstructions` and `summarized()` in `@stefan.inc/feedback-engine/core` are deprecated and go in the next major version.

## 1.10.1

### Patch Changes

- 1f4c632: Open the ProcrastiMate popup and toast links from the shadow host's light-DOM click bubble so popup blockers that inspect `window.event.currentTarget` recognize the user click, detect fake stub windows returned by popup blockers instead of failing silently, focus reused popup windows, and avoid clamping popup coordinates to `0` on negative-offset monitors.

## 1.10.0

### Minor Changes

- d9dc3d6: Remove ProcrastiMate proxy mode (`feedbackProcrastimate()`, `ProcrastimateSheet`, and `url`/`token` on `ProcrastimateConfig`). ProcrastiMate now posts exclusively through the `/feedback` popup on the ProcrastiMate web app using whoever is signed in there: pass `setupFeedbackEngine({ procrastimate: { projects: ['Your Project'] } })`.

## 1.9.0

### Minor Changes

- f2ddd75: - ProcrastiMate can now post through a popup on the ProcrastiMate web app (`/feedback`) using whoever is signed in there, with no hardcoded token, no proxy, and no CORS: pass `setupFeedbackEngine({ procrastimate: { projects: ['Your Project'] } })` without `url`.
  - ProcrastiMate posts only to the projects an app lists, and nothing allows every project. `feedbackProcrastimate()` and `setupFeedbackEngine({ procrastimate })` require a non-empty `projects` list (by name or id), the picker no longer offers the Inbox, and both the dev server's proxy and ProcrastiMate's `/feedback` popup enforce the list.

### Patch Changes

- 0299cad: Everything Escape closes in the editor now also closes with the mouse: a click outside the Share menu closes it, a click outside **Discard feedback?** keeps editing (and Escape there now keeps editing too, instead of asking again), and a webhook post in progress has a **Cancel** button. The editor's close button shows a "Close" tooltip.

## 1.8.0

### Minor Changes

- 56a1dc9: `feedbackProcrastimate({ projects })` lists the only ProcrastiMate projects the picker offers, by name or id, without the Inbox. Each project in the picker also links to its page in ProcrastiMate.

## 1.7.2

### Patch Changes

- a6ec99d: The screenshot shows a scrolled container inside the page where the user had scrolled it, instead of at its top.

## 1.7.1

### Patch Changes

- 5f00331: `feedback-engine init` works from a monorepo's root. It finds the package in the workspace that installed it, as Bun's isolated installs leave it, and writes the section for that workspace's framework, so the skill and the Feedback section sit at the repository's root, where every agent reads them.

## 1.7.0

### Minor Changes

- 82d0a0b: The package now ships the `feedback-accessibility` skill, and `bunx feedback-engine init` links it into your app's `.agents/skills` and adds a Feedback section to `AGENTS.md`, so your agents find the skill and the editor. `__feedbackEngine.capture()` returns a screen's JSON export without opening the editor, for agents that check what each tap selects. The skill's tap replay is now `scripts/taps.js`, run with `node` or `bun`, in place of the Python script.

### Patch Changes

- 4dbf098: The screenshot stays sharp on high-density screens. The page is copied once as vector images, so the editor redraws the part in view at the screen's resolution at any zoom, and the image export renders at the screen's pixel ratio instead of a scale lowered to fit one canvas. A capture now follows the iOS rules for long pages: it stops at 16,000 device pixels (8,000 CSS pixels on a 2x screen), ends between two rows, and centers on the part on screen when the page was scrolled deep. Pages with images capture much faster in Safari, which used to wait about a tenth of a second per image.

## 1.6.3

### Patch Changes

- 63c7af9: Items and references cycle through 12 distinct colors instead of 8, so the first 12 marked elements never share a color, and no two look alike (red and pink did before).

## 1.6.2

### Patch Changes

- ebb4696: **Copy Error** sits directly under a failure's message, above **Details**, so it stays in view when the details are long.
- 01f1e91: An export that cannot be copied, saved, or shared shows a red toast that stays until it is clicked, and the click opens the whole error with **Copy Error**. The toast used to be green with a check mark and left after three seconds.

## 1.6.1

### Patch Changes

- bb82595: Posting to ProcrastiMate uploads the JSON report as one file, with its name and type, which is how ProcrastiMate now stores files. ProcrastiMate no longer takes the parts earlier versions sent, so an app on an earlier version cannot post a report there.

## 1.6.0

### Minor Changes

- d06d20c: The editor lists every feedback item under the text field. Clicking one edits it, and while you type an `@` reference it picks that item's element. The list starts closed on narrow screens.

## 1.5.0

### Minor Changes

- c95fc4a: `feedbackProcrastimate({ project })` names the ProcrastiMate project the picker opens on, by name or id, in place of the last project posted to. `setupFeedbackEngine({ procrastimate: { project } })` does the same for a proxy of your own.

## 1.4.0

### Minor Changes

- c72f332: The Share menu ends with **New Webhook**, which adds a webhook from the editor: a name, a URL, an optional header, and whether to attach the JSON export and the image export, as PNG or JPEG with a compression. The browser keeps it for the site, and choosing it opens it to send, change, or delete it. Its post carries `title`, `image`, `feedback`, and `device`. Webhooks the app lists keep their request.

## 1.3.0

### Minor Changes

- 45f2c3e: `setupFeedbackEngine({ pinned })` chooses which Share menu entries get a button beside Share, by name, such as `['ProcrastiMate']`. The others stay in the Share menu. Without it, the first two still get one.

### Patch Changes

- 45f2c3e: The editor's header drops the Feedback list button and its sheet. Share now sits left of the pinned buttons, and the header's buttons are plain icons, larger than before, with no round background.

## 1.2.4

### Patch Changes

- 1d55df5: The image export keeps the same margin on every edge and centers the GitHub watermark in the top margin, so the app's details and the screenshot start at the top of the content again.

## 1.2.3

### Patch Changes

- 3d017a5: The image export moves the GitHub watermark to the top corner above the app's details, with a smaller mark. Connectors now match the dashed box's stroke width and have a dot where they leave the card.

## 1.2.2

### Patch Changes

- c385730: The image export puts references that have no card under a small References header, and adds a faint GitHub watermark with the repository's URL at the bottom of the card column.

## 1.2.1

### Patch Changes

- 2fe6e6d: The image export joins each card to its box with an S curve and places cards so their curves avoid other boxes and each other. When one column of cards fits without a crossing, the image drops the other column and is narrower. The environment reads as `Name: value` lines, and each reference without a card of its own gets a `@N file:line title` line under it.

## 1.2.0

### Minor Changes

- 9c151d3: On a phone, holding three fingers still on the screen opens Feedback. A capsule grows at the top center while the fingers are down, and the page is captured after 0.7 seconds. Pass `threeFingerHold: false` to turn it off. Long component names in the editor now wrap instead of pushing the panel past a phone's screen.

## 1.1.0

### Minor Changes

- 05fb2e4: ProcrastiMate and the app's webhooks get buttons with their icons beside Share, up to two, so a post takes one tap. The Share menu lists ProcrastiMate first, with its app icon, then webhooks with `githubIcon`, then the others.

## 1.0.2

### Patch Changes

- a074680: A new feedback item now takes its number before the elements it references. Feedback on a header that references two rows is numbered 1, and the rows are 2 and 3, where before the rows took 1 and 2 and the item took 3. References added while editing an existing item still take the next number.

## 1.0.1

### Patch Changes

- d302c9d: The package's npm page has the full web guide, for Svelte, React, and Next.js, with an editor screenshot and an exported image.

## 1.0.0

### Major Changes

- f3e7373: The first release on npm, as `@stefan.inc/feedback-engine`. It replaces the GitHub install, `github:smirea/feedback-engine`, and `@smirea/feedback-engine` imports become `@stefan.inc/feedback-engine`.
