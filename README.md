# Feedback

**Point at your app. Say what's wrong. Hand an agent the exact component and line of code.**

Shake the device, Alt+Meta+click anything in the browser, or hold three fingers on a phone's browser, tap any component on the frozen screenshot, and write what should change. Feedback exports one file that names every component you flagged, where it lives in the source, and the data it was showing, so an agent can act on the feedback without guessing.

|                                                                                                                                          Tap a component in the editor                                                                                                                                           |                                                                                                                                                                                                                                                                                                                 The `feedback.png` it exports                                                                                                                                                                                                                                                                                                                  |
| :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: |
| <img src="docs/editor.png" alt="The iOS editor in dark mode with Close and Share in the navigation bar above a frozen screenshot with four notes numbered 1 to 4 and an @5 tag on the New List button. The Groceries row, a ListRow, is selected, with its note, Show a progress bar here, an x in the field that removes it, and a closed 4 items list under the field." width="250"> | <img src="docs/export.png" alt="The exported feedback.png: the screenshot with four numbered boxes and the New List button tagged @5. One column on the left holds the app's details as Name: value lines, starting with the example's own Lists: 3, a References line naming @5 as Button New List, and a card per note, each joined to its box by a curve with a dot at each end that crosses no other box. Each card has its note, the component or element, and its file:line. The note on Settings names the New List button as @5_Button, highlighted in the color of that button's box. A faint GitHub mark and the repository's URL sit in the top left corner, above the details." width="520"> |

The iOS editor shows four notes with Share in the toolbar. The fourth points at a second element. Type `@`, tap the element, and the note reads `Move this next to @5_Button`. The export draws that element's box and highlights the token in the same color, so an agent knows which button you meant.

<p align="center">
  <img src="docs/demo.gif" alt="A shake, the Add Feedback pill, four pieces of feedback with one reference, the Share menu, and the exported image" width="270"><br>
  <sub>Four notes, one with a reference, then the exported image. Played at 3.5× speed. <a href="docs/demo.mp4">Full quality video</a></sub>
</p>

Prefer structured data? Share JSON for the whole component tree, each component's data, and the app context you attached, or both in one ZIP. A [webhook](#webhooks) adds a Share entry that posts both to a server of yours in one tap, such as one that files a GitHub issue. With the optional [ProcrastiMate](#procrastimate) integration, the Share menu also posts the feedback as a task.

Platform packages live under `packages/`: `Feedback` for iOS and `@stefan.inc/feedback-engine` for the web, with an entry point for Svelte and one for React. All of them produce the same report ([spec/report.md](spec/report.md)). [spec/features.md](spec/features.md) lists every feature with its status on each platform.

The web package is on npm, with a version for every change and a [changelog](packages/web/CHANGELOG.md). The iOS package has no tagged releases: `master` is the release, so pin a commit when a build has to stay put.

## iOS

Requires iOS 17 or later and Swift 6.

### Add the package

In Xcode, add the package from this repository (or a local checkout with **Add Local…**) and link the `Feedback` library to your app target. In a `Package.swift`:

```swift
.package(url: "https://github.com/smirea/feedback-engine", branch: "master"),
```

### Turn it on

```swift
import Feedback

@main
struct MyApp: App {
    @State private var store: Store

    init() {
        let store = Store()
        _store = State(initialValue: store)
        Feedback.enable()
        Feedback.context("Store") { store }
        Feedback.metadata = { ["Signed in as": store.user?.email ?? "nobody"] }
        Feedback.files = [
            FeedbackFile(name: "store.json") { try JSONEncoder().encode(store.snapshot) },
        ]
    }
    // ...
}
```

- `Feedback.enable()` turns on shake-to-feedback. A shake morphs an **Add Feedback** glass pill out of the top center of the screen, growing from a Dynamic Island–sized capsule, and tapping it opens the editor. Top center sits between a navigation bar's leading and trailing buttons, so the pill covers at most the bar's title. Left alone, the pill morphs back up after 5 seconds, so an accidental shake costs nothing. Leaving the app or locking the phone clears it at once. Wrap the call in `#if DEBUG` if you only want it in development builds.
- `Feedback.context(name) { value }` attaches app state to every JSON export. The closure runs when a capture is taken.
- `Feedback.metadata` adds `label: value` lines under the image export's title, in the order written. They are also the first entries of `environment` in `feedback.json`, after `App`. It runs when a capture is taken.
- `Feedback.files` adds the app's own files to every export but the image: **Data**, **Image + Data**, ProcrastiMate, and webhooks. Each `data` closure runs on the main actor when the capture is taken, so the files match the screenshot, and returns `Data`, or `nil` to leave the file out for a screen with nothing to put in it. Encode a large state in a task of its own to keep the app responsive. Pass `type` to set the media type, which otherwise comes from the name's extension. A file whose closure throws, or takes longer than 10 seconds, is left out, and the editor names it in a red toast. A name may not repeat or be one of Feedback's own, `feedback.json`, `feedback.png`, and `feedback.jpg`: setting such a list stops the app with the reason.
- `Feedback.present()` opens the editor directly from your own trigger, such as a settings button.

### Name your components

Add one modifier at the end of each view's `body`:

```swift
struct TodoRow: View {
    let item: TodoItem
    @State private var isExpanded = false

    var body: some View {
        HStack { /* ... */ }
            .feedback(self)
    }
}
```

`.feedback(self)` names the component after its type, without generic arguments, so `DashboardCard<ProgressView<…>>` is `DashboardCard`. It reports the view's stored properties and its `@State`, `@Binding`, and `@Bindable` values. Closures, `@Environment` values, and other SwiftUI and Combine internals are skipped at any depth, including inside your own helper structs. To choose the name or the data yourself, use `.feedback("TodoRow", data: item)`.

Data reads like code: optionals show their value or `nil`, floating-point numbers keep 3 decimals (3 significant digits below 1), and nested values are written as `Entry(kg: 72.575, note: nil)`. Nesting stops after 3 levels and collections after 10 elements, and a component's data stops at 1,500 characters. Types with a `CustomStringConvertible` description, such as `Date` and `UUID`, use it.

Your own property wrappers are skipped unless they conform to `FeedbackRepresentable`, which reports `feedbackValue` in the wrapper's place. Conform any other type the same way to choose how it reads:

```swift
extension Observe: FeedbackRepresentable {
    var feedbackValue: Any { wrappedValue }
}
```

Untagged views still appear: buttons, text, images, and headers come from the accessibility tree and attach to the smallest tagged component around them. When two tagged views share a frame, such as a card that wraps another tagged view, they attach to the inner one. A button or `NavigationLink` merges everything inside it into one element, such as `Button "Work, 3"`, so the text and counts inside it can't be picked one by one. A tagged component inside the button still can, and its parent is the button. Tag an inner view when it needs feedback of its own.

### Set up your app's coding agents

[`packages/web/skills/feedback-accessibility/SKILL.md`](packages/web/skills/feedback-accessibility/SKILL.md) is the playbook for making screens precise to point at: labels and roles first, Feedback tags only where a tap would otherwise be ambiguous, and a way to check each screen. It lives in the web package, which ships it to npm, and has a section for each platform. A web app links it with `bunx feedback-engine init` ([web README](packages/web/README.md#set-up-your-apps-coding-agents)). A Swift package has no such step, so add this to the app's `AGENTS.md` (or `CLAUDE.md`):

```md
- When you build or change a SwiftUI screen, row, card, or chart, follow Feedback's accessibility skill. Read the latest with `gh api repos/smirea/feedback-engine/contents/packages/web/skills/feedback-accessibility/SKILL.md -H 'Accept: application/vnd.github.raw'`.
```

The command reads the skill from `master`, which is what an iOS app builds against, so the app picks up changes without a copy to update.

### Give feedback

1. Shake the device, then tap **Add Feedback** at the top of the screen within 5 seconds. In the simulator, use **Device › Shake**.
2. Tap the screenshot. The most specific component or element under your finger is selected, and the same part in sibling components, such as the same button in every row, is outlined faintly. Scroll the screenshot to reach content that was off screen, and pinch to zoom in on small targets, up to 4×. Scrolling and zooming also work while you type.
3. Above the feedback field, the selection sits between its parent on the left and its child on the right. Tap either one to move the selection up or down the hierarchy, tap the selection's yellow title to see its component's `file:line`, how many similar parts there are, and its data, or tap the x beside the title to return to the whole screen.
4. Type the feedback and press the arrow. The field grows with the text, up to 60% of the screen. Repeat for as many items as you need.
   To draw on the screenshot, tap the pen icon on the right of the field to switch between Select mode and Draw mode. In Draw mode, drag with one finger to draw freehand strokes in the feedback's color (use two fingers to scroll or pinch-zoom), either on their own or combined with a selected component; a floating undo button removes the last stroke, and Draw mode stays on across items. A drawing needs no text: press the arrow to add it as it is.
   To point at another element in the text, type `@`. While the `@` is the last thing you typed, a tap on the screenshot picks the element to reference instead of moving the selection or drawing, and the faint outlines of similar parts hide. The picked element shows in cyan above the field, with up and down arrows to move to its parent or child. **Insert** replaces the `@` with a token such as `@1_Dialog`. Items and references share one count, so the number is the element's own: the item on it, if any, has the same number, and no two boxes ever show the same one. The element keeps that number for the whole capture, so referencing it again inserts the same token, and its box gets an `@1` tag in its corner. Typing anything else instead leaves reference mode.
   To point at a drawing instead, tap **Draw** beside the hint after typing `@` and draw with one finger (two fingers still scroll and pinch). The first stroke replaces the `@` with a token such as `@2_Drawing`, with its own number and color, and further strokes add to that drawing until you type or tap **Done**. Undoing its only stroke brings the `@` back.
5. Tap inside a numbered box (or tap a drawing's or screen note's numbered badge) to bring back that item's feedback and edit it, then press the checkmark to save. Tap the same spot again, or step to the child, to give feedback on something inside the box instead. Feedback belongs to one level: stepping to the parent or child shows theirs, or a blank field for a new item.
   To remove an item, press the x in the field while you edit it, or swipe it to the left in the list of items. The list is beside the screenshot in a wide window, and under the field in a narrow one. A short swipe uncovers a remove button, and a long one removes the item at once. While you type a new item, the x clears the text and any draft strokes.
6. Tap **Share** and pick what to send. Destinations without a button of their own come first. **Image** is one `feedback.png` with the boxes, each item's text and code location with its references highlighted in their colors, and the environment. **Data** is one `feedback.json` with every item, the whole component tree, the component data, and the attached context, without the screenshot, or a `feedback.zip` of it and the app's [files](#turn-it-on) when there are any. **Image + Data** is both, and the app's files, in one `feedback.zip`. In the share sheet, **Copy Feedback** puts the export on the clipboard, ready to paste into a chat with an agent, and other targets, such as Messages, Notes, or Files, receive it too.
7. In an app set up for [ProcrastiMate](#procrastimate), **ProcrastiMate** opens a sheet immediately from the shared App Group catalog with the task's name and where it goes: the one project and section the app names, and who shared it when the project is someone else's. There is nothing to pick and no network wait. The task name starts as the screen's navigation title, `Feedback`, and the number of items, such as `Groceries Feedback: 3 changes`. **Add** writes the post, annotated image, `feedback.json`, and the app's files straight into the shared App Group inbox (`procrastimate-feedback/inbox/<uuid>/`) and closes at once, even offline, showing a green toast; tap the toast to open the task in ProcrastiMate (`procrastimate://task/<uuid>`). ProcrastiMate ingests the folder locally on launch, foreground, or deep link, creates the task and attaches the files offline, and syncs them once online. If you leave the generated placeholder title untouched, ProcrastiMate's server summarizes the items after the task syncs and renames it (such as `3 Groceries Feedback: bigger titles, remove the share button`); any title edited before posting or offline before sync stays untouched. If ProcrastiMate is signed out or the target project is missing, the sheet explains it inline with **Add** disabled.
8. Tap **Close** to return to the app. If some items were never shared, Feedback asks before it discards them. The text field that had focus before the editor opened gets it back.

While the editor is open, VoiceOver and UI automation see only the editor. Its text stops growing at the largest standard Dynamic Type size, so the screenshot keeps room at accessibility sizes.

### How capture works

- The screenshot and the tagged components are read at the moment you tap the feedback button. Each `.feedback` modifier places a plain `UIView` behind its view, and a capture walks the view hierarchy to find them. Tagging costs nothing per frame.
- Component nesting follows the SwiftUI hierarchy, so parents in the export are the real logical parents.
- When the screen has a scrolling list or scroll view that covers at least half of it, the capture covers that content at full length. Feedback covers the app with the frozen screenshot, scrolls through the content one screen at a time, reads each step, and then restores the scroll position. The editor opens at the part that was on screen. On iPhone Duo, the side controls appear once at that position and stay selectable there. Folding or unfolding the phone keeps your place in the screenshot.
- A sheet expanded to full height is captured the same way when its own list or scroll view covers at least half the screen. The sheet grows with its content, and the screen behind it stays as it was. A sheet at a smaller detent floats over the screen, so it is captured as it looks.
- SwiftUI only exposes accessibility elements while an assistive client is running. During a capture Feedback turns on accessibility automation, which is the same private switch XCTest and Cash App's AccessibilitySnapshot use, and then restores it. The first capture in a process pauses for about a second while UIKit loads its accessibility support. Later captures take a few milliseconds.
- Presented sheets, alerts, and open menus are separate layers. Taps on a sheet only select what is inside the sheet, and the items of an open menu can be picked one by one. Whatever a sheet or cover hides completely is left out of the tree, so a full-screen cover exports only its own content.
- The keyboard is drawn by a system process, so a capture can't contain it. Feedback draws a gray "Keyboard" block in its place, so the bars above it stay where they were, and taps there select the keyboard instead of the content under it.

### Limits

- Only the largest vertical scroll view of the topmost screen or expanded sheet is captured at full length, and only when nothing floats over it, such as a menu, the keyboard, or an extra window for a toast. Other scroll views, such as horizontal carousels, show what was on screen.
- A full-length capture stops at 16,000 pixels, about 5,300 points on a 3x screen, and ends between two rows. A capture with a long list also takes longer, because each screen of content is read in turn.
- Scrolling during a capture is real scrolling. Code that reacts to it, such as infinite-scroll loading, runs.
- The accessibility switch is private API, looked up at runtime. If a future iOS removes it, captures still work with tagged components only. Be careful about shipping it in App Store builds.
- `.feedback(self)` reads `@Binding` values when a capture is taken. A binding whose getter can trap, such as `Binding(get: { selection! })`, crashes the capture the same way it would crash a redraw. Pass explicit `data:` for those views.
- Components inside lazy containers, such as `List` and `LazyVStack`, appear only for rows that exist on screen, except in the scroll view captured at full length.

## Web

`@stefan.inc/feedback-engine` has one entry point per framework, `/svelte` and `/react`. A Svelte app builds with Vite. A React app builds with Vite or with [Next.js](packages/web/README.md#nextjs). The package ships TypeScript and Svelte source, and your app's bundler compiles it. The editor is the same in both: Svelte components in a shadow root. A React app needs no Svelte setup, because the package's Vite plugin or Next.js config compiles the editor.

```sh
bun add @stefan.inc/feedback-engine
```

|                                                                                                                                                                                             The editor in the browser                                                                                                                                                                                             |                                                                                                                                                                                                                                                                                               The `feedback.png` it exports                                                                                                                                                                                                                                                                                               |
| :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: | :-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------: |
| <img src="docs/web-editor.png" alt="The Feedback editor in Google Chrome over the React example: the page's screenshot on the left with four notes numbered 1 to 4 and an @5 tag on the New List button, under it the Groceries row, a ListRow, selected with its note, Show a progress bar here, in the field, and on the right a column with Close, Share, and all four notes, each with its number, target, text, and an x that removes it." width="320"> | <img src="docs/web-export.png" alt="The feedback.png exported from the browser: the page with four numbered boxes and the New List button tagged @5. One column on the left holds the app's details as Name: value lines, a References line naming @5 with its file:line, and a card per note, each joined to its box by a curve with a dot at each end that crosses no other box. Each card has its note, the component or element, and its file:line. The note on Settings reads Move this next to @5_Button. A faint GitHub mark and the repository's URL sit in the top left corner, above the details." width="520"> |

Four notes on the React example in Google Chrome, the last one with a reference to the New List button. Each card names its component or element and the `file:line` it comes from, such as `src/components/ListRow.tsx:4`.

The web guide, with the setup for Svelte, React, and Next.js, is in [packages/web/README.md](packages/web/README.md), which is also the package's page on [npm](https://www.npmjs.com/package/@stefan.inc/feedback-engine).

## Webhooks

A webhook is a Share entry of your own. Choosing it posts the image export and the JSON export to your server in one request, with nothing to fill in, and a toast links to whatever the server made. List any number of them when you set Feedback up:

```swift
Feedback.webhooks = [
    FeedbackWebhook(name: "GitHub Issue", url: URL(string: "https://hooks.example.com/feedback")!, image: Feedback.githubIcon),
]
```

```ts
import { githubIcon, setupFeedbackEngine } from "@stefan.inc/feedback-engine/svelte"; // or '/react'

setupFeedbackEngine({
  webhooks: [
    { name: "GitHub Issue", url: "https://hooks.example.com/feedback", image: githubIcon },
  ],
});
```

Each webhook also takes `headers` and `query`, as fixed values or as a function that runs when the post is made, for a token the user only has once signed in. Someone using the app can also add a webhook of their own from **New Webhook**, last in the Share menu, with a header and a choice of attachments, and the device keeps it. [docs/webhooks.md](docs/webhooks.md) has the request, the answer a server gives, and a server that files every post as a GitHub issue, in `examples/github-webhook`.

The first two of ProcrastiMate and the webhooks also get a button beside Share. To choose them yourself, list their names in `pinned`, and the rest stay in the Share menu:

```swift
Feedback.pinned = ["ProcrastiMate"]
```

```ts
setupFeedbackEngine({ webhooks, pinned: ["ProcrastiMate"] });
```

On iOS, the first available pinned destination is the primary toolbar action. If no pins are available or you set `Feedback.pinned = []`, **Share** is primary. On iPhone Duo, iOS places the primary action just below **Close** when the toolbar moves to the side.

## ProcrastiMate

[ProcrastiMate](https://github.com/smirea/procrastimate) is the task app that Feedback's author files feedback into. The integration is optional and off until you set it up. Without it, the Share menu has **Image**, **Data**, and **Image + Data**, and nothing in the editor mentions ProcrastiMate.

- **Web.** Pass `procrastimate: { project: 'Your Project', section: 'Your App' }` to `setupFeedbackEngine()` to post through a popup on the ProcrastiMate web app using whoever is signed in there (no token, no proxy), as under [Post to ProcrastiMate](packages/web/README.md#post-to-procrastimate).
- **iOS.** The Share menu lists **ProcrastiMate** only in an app whose entitlements include the shared App Group `group.com.stefan.shared` and that sets `Feedback.procrastimateProject`. While signed in, ProcrastiMate publishes its local projects and sections to `procrastimate-feedback/catalog.json` inside that container (and deletes it on sign-out). Feedback reads that catalog locally and writes posts straight into `procrastimate-feedback/inbox/<uuid>/` with zero network calls; ProcrastiMate ingests them into its local database and attachment upload queues on launch, foreground, or when opened via `procrastimate://task/<uuid>`, and syncs them once online. A project someone shared with the poster to edit works too: the task lands in its owner's space under the poster's name, and a guest's post into a missing section lands at the project's top, or in the only section shared with them when the project was shared by its sections, since a guest cannot add sections.

  **Setting up another iOS app:**
  1. Add `group.com.stefan.shared` to `com.apple.security.application-groups` in the **main app target's** entitlements file only (never widgets or watch extensions).
  2. Set `Feedback.procrastimateProject` (by id, or by name ignoring case, e.g. `"Feedback"`), `Feedback.procrastimateSection` (the app's section, created locally when missing in the poster's own project), and optionally `Feedback.pinned = ["ProcrastiMate"]`.
  3. Ensure simulator builds sign ad hoc (`CODE_SIGN_IDENTITY=-`, not `CODE_SIGNING_ALLOWED=NO`) so the simulator embeds the App Group entitlement.
  4. **Confirm Apple Developer Portal assignment before pushing/archiving:** Apple's App Store Connect API cannot create or assign App Groups (`/appGroups` returns 401), and `xcodebuild -allowProvisioningUpdates` will not assign an unassigned group, so device builds and TestFlight `-exportArchive` fail until `group.com.stefan.shared` is enabled on the app's bundle ID in [Apple Developer Portal → Identifiers](https://developer.apple.com/account/resources/identifiers/list/bundleid) (`<bundle-id>` → **App Groups** → **Configure** → tick `group.com.stefan.shared` → **Save**). When an agent adds `group.com.stefan.shared` to an app, commit locally and ask the owner to confirm they enabled the group on that bundle ID before pushing to `master` or triggering TestFlight/device archiving.

## Example apps

`examples/todo-ios` is a small todo app with lists, a list detail screen, an edit sheet, and settings. Every screen is tagged. Run it with:

```sh
cd examples/todo-ios
./scripts/run
```

`examples/todo-svelte` and `examples/todo-react` are the same app for the web: a SvelteKit SPA, and a React app with React Router. Run them from the repository root with:

```sh
bun install
bun run dev         # the Svelte app, at http://127.0.0.1:6180
bun run dev:react   # the React app, at http://127.0.0.1:6185
```

Both run from a fresh clone. The tracked `.env` has every default, and no account or token is needed.

## Development

You need [Bun](https://bun.sh) 1.4 or later and Node.js 22 or later for the web side, and Xcode 27 with Swift 6 for iOS.

```sh
bun install
bun run hooks   # once per clone, for the git hooks that lint, type-check, and test what you commit
```

```sh
swift build   # compiles the package for macOS
swift test    # the core's rules: tree building, hit-testing, stitching, the JSON export, webhooks, and the shared fixture
```

```sh
bun run lint        # oxlint
bun run lint:ci     # the same without fixes, then the checks on spec/features.md and the packed package's files
bun run typecheck   # each example app, svelte-check for the web package, then the repository's TypeScript
bun test            # the web core's rules, the Vite plugin, webhooks, and the shared fixture
bun run test:web    # how the page is read in Chromium and WebKit, then in a Svelte, a React, and a Next.js app that install the packed package
```

`bun run test:web` needs Playwright's browsers once:

```sh
bunx playwright install chromium webkit
```

### Releases

Every push to `master` that passes CI releases the web package. A change to `packages/web` carries a changeset, a file in `.changeset/` that names the level of the release and the line for the changelog:

```md
---
"@stefan.inc/feedback-engine": minor
---

Webhooks post the image and the report to an app's own server from the Share menu.
```

`bunx changeset add` writes one. A major release is only for a change that breaks an app that upgrades without editing its code. The release workflow versions the package, writes `packages/web/CHANGELOG.md`, publishes to npm with provenance, and commits the version to `master`. A pull request or a push that changes the package without a changeset fails its check.

### Environment

`.env` is tracked and holds the defaults: `UI_PORT` for the Svelte example, with the React example five ports above it, where ProcrastiMate is and the project and section the examples post to, and the examples' [webhook](docs/webhooks.md#try-it-in-the-example-apps). To change a value on your machine, put it in `.env.local`, which git ignores and which the example apps read after `.env`.

### A name instead of a port

`.env` also names `feedback-engine.localhost` as the Svelte example's host. [mac-project-manager](https://github.com/smirea/mac-project-manager) (`mpm`) gives a dev server such a name over HTTPS and forwards it to a port. It is optional.

```sh
mpm alias set feedback-engine 6180
```

`bun run dev` then also answers at `https://feedback-engine.localhost`. The React example has no name, so open it at its port.
