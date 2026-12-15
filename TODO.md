# To do

Work planned for later, one step at a time, with CI passing after each step.

- [ ] **Raise test coverage to 100% and set the CI coverage check back to 100%.** Coverage of `src/` is 94.97% (15 December 2026, up from 91.84% after new unit tests for inspect and the Object, Array, console, Date, RegExp, String and Iterator built-ins), and [scripts/test-coverage.sh](scripts/test-coverage.sh) only asks for 90% there, where a local run asks for 100%. Most of the gap is runtime code that only compiled programs run, such as `src/runtime/generator.zig`, `async-function.zig`, `module-records.zig`, `function.zig` and `inspect.zig`, which kcov does not measure because the coverage run does not run the compiled examples under it. The rest is the macOS and Windows platform layers (`src/runtime/platform-macos.zig` and `platform-windows.zig`), which cannot run on the Linux runner, and smaller gaps spread over the compiler and the rest of the runtime.
