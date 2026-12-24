import { $ } from "bun";

// This build only proves that the example app and the package's UIKit files compile: nothing runs or ships its output. A
// generic simulator destination would compile every target for x86_64 too, and optimize whole modules for both.
const compileOnly = [
  "ARCHS=arm64",
  "SWIFT_OPTIMIZATION_LEVEL=-Onone",
  "SWIFT_COMPILATION_MODE=singlefile",
  "GCC_OPTIMIZATION_LEVEL=0",
  "DEBUG_INFORMATION_FORMAT=dwarf",
  "COMPILER_INDEX_STORE_ENABLE=NO",
];

switch (Bun.argv[2]) {
  case "package":
    // `swift test` compiles the package for macOS before it runs the tests, so it is the compile check too.
    await $`swift test`;
    break;
  case "app":
    // `swift test` targets macOS and skips every `#if canImport(UIKit)` file. The example app links the package, so its build compiles them.
    await $`xcodebuild build -project App.xcodeproj -scheme App -derivedDataPath DerivedData/ci -clonedSourcePackagesDirPath DerivedData/SourcePackages CODE_SIGNING_ALLOWED=NO -configuration Release -destination ${"generic/platform=iOS Simulator"} ${compileOnly}`.cwd(
      "examples/todo-ios",
    );
    break;
  default:
    throw new Error(`Unknown Swift task: ${Bun.argv[2]}`);
}
