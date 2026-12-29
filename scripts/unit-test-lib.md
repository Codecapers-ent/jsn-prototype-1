# unit-test-lib.sh

The test runner and result parsing that [test-unit.sh](test-unit.md) and [test-coverage.sh](test-coverage.md) share, so the plain run and the run under kcov run the unit tests the same way and fail on the same things. It is sourced, not run.

- `start_unit_tests <binary> [command...]` starts `zig-out/bin/<binary>` in the background, under the command given, such as kcov and its options, or plainly when none is given, with its output in `<log_directory>/<binary>.log`.
- `finish_unit_tests <binary> <folder>` waits for it, adds its log to `unit-tests.log` and each test's result to `unit-tests.results`, and sets `exit_code` to 1 when the binary exited with an error: a failed test, a crash or a leak the debug allocator found. A test that fails with a message prints the message after its name and `FAIL` on a line of its own, and that test is counted as failed too.

The caller sets `log_directory`, `results_file` and `exit_code=0` first.
