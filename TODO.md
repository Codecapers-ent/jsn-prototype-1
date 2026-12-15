# To do

Work planned for later, one step at a time, with CI passing after each step.

- [ ] **Raise test coverage to 100% and set the CI coverage check back to 100%.** Coverage of `src/` is 91.84% in CI (15 December 2026), and [scripts/test-coverage.sh](scripts/test-coverage.sh) only asks for 90% there, where a local run asks for 100%. Most of the gap is runtime code that only compiled programs run, such as `src/runtime/generator.zig`, `async-function.zig`, `module-records.zig`, `function.zig` and `inspect.zig`, which kcov does not measure because the coverage run does not run the compiled examples under it. The rest is the macOS and Windows platform layers (`src/runtime/platform-macos.zig` and `platform-windows.zig`), which cannot run on the Linux runner, and smaller gaps spread over the built-ins and the compiler.
