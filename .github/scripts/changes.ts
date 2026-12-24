import { $ } from "bun";
import { appendFileSync } from "node:fs";
import { extname } from "node:path";
import { env } from "node:process";
import { devDependencies } from "../../package.json";

const { BASE_SHA: base, HEAD_SHA: head, EVENT_NAME: event, GITHUB_OUTPUT: output } = env;
if (!head || !event || !output) throw new Error("Missing change detection environment");

// A force-push leaves `before` pointing at a commit the new history lacks.
const missingBase =
  !base ||
  /^0+$/.test(base) ||
  (await $`git cat-file -e ${base}^{commit}`.nothrow().quiet()).exitCode !== 0;
const full = event === "workflow_dispatch" || missingBase;
const comparison = event === "pull_request" ? `${base}...${head}` : `${base}..${head}`;
// `spec/` is documentation that the checks read, so it counts as code.
const isDocs = (name: string) =>
  !name.startsWith("spec/") &&
  ([".md", ".rst"].includes(extname(name).toLowerCase()) || name.startsWith("docs/"));
const paths = (
  full ? [] : (await $`git diff --name-only -z ${comparison}`.text()).split("\0")
).filter((name) => name && !isDocs(name));
const isSwift = (name: string) =>
  ["packages/ios/", "examples/todo-ios/", "Package.swift", "spec/fixtures/"].some((prefix) =>
    name.startsWith(prefix),
  );
const common = full || paths.some((name) => name.startsWith(".github/"));
const web = common || paths.some((name) => !isSwift(name));
const swift = common || paths.some(isSwift);

// The browser suite's container image has to match the installed Playwright, so its tag comes from package.json.
appendFileSync(
  output,
  `web=${web}\nswift=${swift}\nplaywright=${devDependencies.playwright}\n`,
);
