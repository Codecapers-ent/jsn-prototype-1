#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/builtins/temporal and its subfolders with node v26,
# compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover Temporal.Duration: making durations, arithmetic, comparing, rounding, totals, strings
# and the errors for bad fields, options and receivers; and Temporal.Instant, Temporal.Now and
# Date.prototype.toTemporalInstant: epochs, parsing, arithmetic, differences, rounding, strings
# in time zones and their errors; and Temporal.PlainDate and Temporal.Now.plainDateISO: dates from
# numbers, fields and strings, the calendar getters, arithmetic, differences with rounding, with(),
# strings and their errors; and Temporal.PlainTime and Temporal.Now.plainTimeISO: times from
# numbers, fields and strings, arithmetic, differences, rounding, with(), strings and their errors;
# and Temporal.PlainDateTime, PlainDate.prototype.toPlainDateTime and
# Temporal.Now.plainDateTimeISO: date-times, arithmetic across midnight, differences in every unit,
# rounding, with(), strings and their errors; and Temporal.PlainYearMonth and
# Temporal.PlainMonthDay: year-months and month-days, the leap day, arithmetic, differences,
# with(), toPlainDate, strings and their errors; and Temporal.ZonedDateTime and the conversions to
# it: time zones, daylight saving gaps and overlaps, arithmetic, differences in the zone's days,
# rounding, transitions, strings and their errors.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-builtins-temporal.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/temporal with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/temporal
