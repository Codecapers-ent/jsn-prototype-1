#!/usr/bin/env bash
#
# Performance test: generates one module of about 32 MiB that uses every area of the parser's
# grammar, parses it with `--parse` and the jsn compiler given as the first argument, printing the
# tree to /dev/null, and checks the parse time and peak memory against their targets. The module
# repeats one block of code, with a number in each top-level name so no name is declared twice,
# and the parser keeps one top-level item at a time, so the peak memory stays the same whatever
# the size of the file.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-parse.sh <compiler>" >&2
  echo "Parses a generated 32 MiB module with '<compiler> --parse' and checks its time and" >&2
  echo "memory targets." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start parse

module_size=$((32 * 1024 * 1024))
time_target_seconds=2.0
memory_target_kib=$((16 * 1024))

#
# One repetition of the module. Each `@` becomes the number of the repetition, so every
# top-level name, export name and label is new.
#
cat > "$perf_work_directory/block.js" <<'EOF'
#!/usr/bin/env node
import def@, { a@ as b@, "string @" as c@ } from "./module@.js" with { type: "json" }
import * as namespace@ from "./namespace.js"
export * as all@ from "./all.js"
export { b@ as "exported @" }
export const e@ = 1, { f@, g@: [h@ = 2, , ...i@] } = object
/* A block comment
   over two lines. */
export async function* generator@(first, second = 1, { third }, [fourth], ...rest) {
  yield* rest
  const received = yield first
  for await (const item of source) yield item
  return await second
}
label@: for (let index = 0; index < 10; index++) {
  if (index % 2) continue label@
  else if (index > 8) break label@
  else ;
}
class Shape@ extends Base {
  #radius = 1
  static count = 0
  static { Shape@.count++ }
  constructor(radius) { super(); this.#radius = radius }
  get area() { return Math.PI * this.#radius ** 2 }
  set area(value) { this.#radius = Math.sqrt(value / Math.PI) }
  static create() { return new Shape@(1) }
  async *points() { yield await this.#radius }
  has(object) { return #radius in object }
  ["computed" + "Name"]() { return super.toString() }
}
{
  const template = `before ${value + 1} middle ${`nested ${deep}`} after`
  const tagged = tag`raw \unicode ${value}`
  const pattern = /(?<word>[a-z]+)\s*[/\]]/giu
  const numbers = [0, 42, 3.14, .5, 6.02e23, 0x1F, 0o17, 0b101, 1_000_000, 10n, 0xFFn]
  const strings = ["double", 'single', "escapes \n\t\x41\u0041\u{1F600}", "caf\u00e9"]
  const literal = { a, b: 1, [c]: 2, "d e": 3, 4: 5, method() {}, get f() { return 1 },
    set f(value) {}, async g() {}, *h() {}, ...spread }
  let result = a?.b?.[c]?.(d) ?? (e || f && g | h ^ i & j == k != l === m !== n)
  result = o < p > q <= r >= s << t >> u >>> v + w - x * y / z % 2 ** 3 ** 4
  result = typeof a + void b + !c + ~d + -e + +f, delete g.h, ++i, j--
  result = a instanceof B ? c in d : new E(...f)
  result += 1; result -= 1; result *= 2; result /= 2; result %= 3; result **= 2
  result <<= 1; result >>= 1; result >>>= 1; result &= 1; result |= 1; result ^= 1
  result &&= a; result ||= b; result ??= c
  ;[result, , ...others] = [1, 2, 3]
  ;({ result, nested: { deeper = 1 } = {} } = source)
  const arrow = async (first, { second } = {}, ...rest) => await first
  const short = value => value * 2
  const blockArrow = () => { return this }
  const generatorFunction = function* named() { yield }
  const meta = import.meta.url
  const dynamic = import("./dynamic.js", { with: { type: "json" } })
  const chain = a.b.c(d)(e)[f].g`h`
  function inner() { return new.target }
  switch (result) {
    case 1:
    case 2: inner(); break
    default: { inner() }
  }
  try { throw new Error("failure") } catch ({ message }) { inner(message) } finally { done() }
  try { risky() } catch { recover() }
  for (const key in literal) continue
  for (const [key, entry] of entries) {}
  for (;;) break
  while (result > 0) result--
  do result++; while (result < 10)
  debugger
  await promise
}
EOF

#
# The block repeated until the module reaches module_size, with the hashbang line only at the
# start of the file.
#
block_size=$(wc -c < "$perf_work_directory/block.js")
repetition_count=$(((module_size + block_size - 1) / block_size))
awk -v repetition_count="$repetition_count" '
  { lines[NR] = $0 }
  END {
    for (repetition = 0; repetition < repetition_count; repetition++) {
      for (line = 1; line <= NR; line++) {
        if (line == 1 && repetition > 0) {
          continue
        }
        text = lines[line]
        gsub(/@/, repetition, text)
        print text
      }
    }
  }' "$perf_work_directory/block.js" > "$perf_work_directory/main.js"

perf_measure "$1" --parse "$perf_work_directory/main.js" > /dev/null
perf_check "Parse time" "$perf_seconds" "$time_target_seconds" s
perf_check "Peak memory" "$perf_peak_kib" "$memory_target_kib" KiB
perf_test_finish "A $(($(wc -c < "$perf_work_directory/main.js") / 1024 / 1024)) MiB module parsed in $perf_seconds s with a peak of $perf_peak_kib KiB."
