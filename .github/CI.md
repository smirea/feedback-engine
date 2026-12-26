# Continuous integration

`workflows/ci.yml` runs checks, tests, and builds on pull requests, pushes to `master`, and manual dispatches, one job per check, all in parallel. A newer push cancels the run in progress. All CI helpers run with Bun, pinned by `.bun-version`.

The Bun jobs run on every change, one per root script: `lint:ci`, `typecheck`, `test`, and `build`, the same scripts the commit hook calls. Each times out after 5 minutes. `lint:ci` also runs `scripts/check-features.ts` and `scripts/check-package.ts`.

The web job sits behind `changes`, which runs `scripts/changes.ts`. When its inputs did not change, it reports success without a browser run. Documentation changes are ignored, except under `spec/`, which the checks and tests read. Workflow changes and manual dispatches run it. Edit `scripts/changes.ts` when the layout changes. A failure in change detection fails the web job too.

Actions are pinned to commit SHAs. Dependabot checks for action updates weekly.

The web jobs run the browser suite, `test:web`, as two jobs: `scene` reads pages of `examples/todo-svelte` and `examples/todo-react` on their dev servers in Chromium and WebKit, and `consumer` reads three separate apps, Svelte, React, and Next.js, that install the packed package. It never drives the editor, and no git hook runs it. Neither installs system packages, because Ubuntu's mirrors stalled runs for 10 to 20 minutes. `scene` runs in Playwright's container image, whose tag `changes` reads from the `playwright` version in `package.json`, so pin that version exactly. `consumer` needs only Chromium, whose libraries the runner has. Keep CI checks read-only. `.bun-version` and `packageManager` pin Bun. Update them together. Commit `bun.lock` after changing dependencies. The Bun jobs cache package downloads. Every job that installs uses `--frozen-lockfile`.

CI never installs or runs env-manager. The committed `env.ts` validates the environment, and every variable it requires has a default in the tracked `.env`, which Bun loads for the scripts CI runs from the repository root. A job that needs a real credential takes it from a GitHub Actions secret in its `env:`. Keep the defaults harmless and complete enough for CI. Never commit `.env.local`.

Pull requests also run `changeset`, which fails when the web package changed without a changeset since the base. `.changeset/config.json` counts `packages/web/src`, tests aside, and `packages/web/package.json` as changes. The pre-push hook runs the same check against `origin/master`.

No CI check needs a Mac. The pre-push hook runs `swift test` when `Package.swift`, `packages/ios`, or `spec/fixtures` change. It targets macOS and skips the package's UIKit files, so build `examples/todo-ios` before you push a change to those.

<!-- Recorded by claude-code/claude-opus-5-6 (unknown) at the user's request of 2026-12-25, for Swift tests in every repo. In two months they caught nothing in 751 finished CI runs, while GitHub cancelled up to 42% of a week's Mac jobs because it had no runner. -->

## Releases

`workflows/release.yml` runs after every CI run on a push to `master` and acts only when CI passed. It runs `scripts/release.ts`, which:

1. Stops when `master` has moved past the commit CI tested. The CI run for the newer commit releases it.
2. Runs `changeset version` when changesets are pending, which bumps `packages/web/package.json`, writes `packages/web/CHANGELOG.md`, and deletes the changesets. `bun install` then updates the workspace's version in `bun.lock`.
3. Publishes the package with `npm publish` unless npm already has that version.
4. Commits the version as `github-actions[bot]` and pushes it to `master`. A push made with the workflow's token starts no CI run, so a release never triggers another.

Publishing comes before the push so a rerun converges: npm skips a version it has, and the commit is pushed then. npm trusts this workflow by its file name through [trusted publishing](https://docs.npmjs.com/trusted-publishers), so no token is stored anywhere, and every version carries provenance. Renaming `release.yml` breaks publishing until the trusted publisher on npmjs.com names the new file. The package's npm settings disallow publishing with tokens.
