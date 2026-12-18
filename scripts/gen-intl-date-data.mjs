//
// Writes src/runtime/builtins/intl-date-table.zig, the English calendar data Intl.DateTimeFormat
// formats with: month, weekday, era and day-period names, the day-period rules, the standard
// date and time patterns, the skeleton-to-pattern table ICU's DateTimePatternGenerator starts
// from, and the interval patterns ICU's DateIntervalFormat uses. It reads ICU's locales/en.txt,
// locales/root.txt and misc/dayPeriods.txt. See gen-intl-date-data.md.
//

import { readFileSync, writeFileSync } from "node:fs"
import { parse_icu } from "./icu-resource.mjs"

const [en_path, root_path, day_periods_path] = process.argv.slice(2, 5)
const output = process.argv[5] ?? "src/runtime/builtins/intl-date-table.zig"
if (!day_periods_path) {
  console.error("usage: node scripts/gen-intl-date-data.mjs <locales/en.txt> <locales/root.txt> <misc/dayPeriods.txt> [output]")
  process.exit(2)
}

function fail(message) {
  console.error(message)
  process.exit(1)
}

const locales = {
  en: parse_icu(readFileSync(en_path, "utf8")).root,
  root: parse_icu(readFileSync(root_path, "utf8")).root,
}

//
// Looks a resource up by path, the way ICU does: in en first, then in root, following aliases.
//
function lookup(path) {
  for (const name of ["en", "root"]) {
    let node = locales[name]
    let found = true
    for (let index = 0; index < path.length; index++) {
      if (!node.map.has(path[index])) {
        found = false
        break
      }
      node = node.map.get(path[index])
      if (node.type === "alias") {
        const target = node.list[0].replace(/^\/LOCALE\//, "").split("/")
        return lookup([...target, ...path.slice(index + 1)])
      }
    }
    if (found) return node
  }
  fail(`missing resource ${path.join("/")}`)
}

const gregorian = ["calendar", "gregorian"]
const strings = (path) => lookup([...gregorian, ...path]).list

const month_names = ["format", "stand-alone"].map((context) =>
  ["abbreviated", "wide", "narrow"].map((width) => strings(["monthNames", context, width])),
)
const day_names = ["format", "stand-alone"].map((context) =>
  ["abbreviated", "wide", "narrow", "short"].map((width) => strings(["dayNames", context, width])),
)
const era_names = ["abbreviated", "wide", "narrow"].map((width) => {
  const node = lookup([...gregorian, "eras", width])
  return [node.map.get("0").list[0], node.map.get("1").list[0]]
})
const am_pm = [strings(["AmPmMarkersAbbr"]), strings(["AmPmMarkers"]), strings(["AmPmMarkersNarrow"])]

const periods = ["midnight", "noon", "morning1", "afternoon1", "evening1", "night1"]
const day_periods = ["abbreviated", "wide", "narrow"].map((width) => {
  const node = lookup([...gregorian, "dayPeriod", "format", width])
  return periods.map((period) => (node.map.has(period) ? node.map.get(period).list[0] : null))
})

//
// The day-period rules: the period of each hour, and whether midnight and noon have their own.
//
const day_period_file = parse_icu(readFileSync(day_periods_path, "utf8")).root
const rule_set = day_period_file.map.get("rules").map.get(day_period_file.map.get("locales").map.get("en").list[0])
const hour_of = (text) => Number(text.split(":")[0])
const period_of_hour = new Array(24).fill(null)
let has_midnight = false
let has_noon = false
for (const [period, rule] of rule_set.map) {
  if (rule.map.has("at")) {
    if (period === "midnight") has_midnight = true
    else if (period === "noon") has_noon = true
    else fail(`unexpected rule ${period}`)
    continue
  }
  const from = hour_of(rule.map.get("from").list[0])
  const before = hour_of(rule.map.get("before").list[0]) % 24
  for (let hour = from; hour !== before; hour = (hour + 1) % 24) period_of_hour[hour] = periods.indexOf(period)
}
if (period_of_hour.some((period) => period === null || period < 2)) fail("day-period rules leave an hour out")


//
// The pattern data of one calendar: its standard patterns, its availableFormats (en's entries
// in order, then root's that en lacks; ICU skips the entries that are plural tables, which hold
// more than one pattern), its appendItems by DateTimePatternGenerator field and its
// intervalFormats. English has no ISO 8601 data of its own, so that calendar's comes from root.
//
const append_names = [
  "Era", "Year", "Quarter", "Month", "Week", null, "Day-Of-Week", null, null, "Day", null, "Hour",
  "Minute", "Second", null, "Timezone",
]
const interval_fields = { G: 0, y: 1, M: 2, d: 3, a: 4, B: 4, h: 5, H: 5, m: 6 }

function calendar_data(calendar) {
  const path = ["calendar", calendar]
  const patterns = lookup([...path, "DateTimePatterns"]).list
  if (patterns.length < 9) fail(`unexpected ${calendar} DateTimePatterns`)

  const available_formats = []
  const seen = new Set()
  for (const name of ["en", "root"]) {
    const node = locales[name].map.get("calendar").map.get(calendar)?.map.get("availableFormats")
    if (!node || node.type === "alias") continue
    for (const [skeleton, value] of node.map) {
      if (seen.has(skeleton) || value.list.length !== 1 || typeof value.list[0] !== "string") continue
      seen.add(skeleton)
      available_formats.push([skeleton, value.list[0]])
    }
  }

  const append_items = append_names.map((name) => {
    if (name === null) return null
    return lookup([...path, "appendItems", name]).list[0]
  })

  //
  // intervalFormats, ordered the way ICU's hash table of them iterates: its slots in index
  // order, where each skeleton lands by its UTF-16 hash with open addressing, in a table of 127
  // slots (ICU's default size, which 30-odd entries never grow).
  //
  const interval_fallback = lookup([...path, "intervalFormats"]).map.get("fallback").list[0]
  const intervals = new Map()
  for (const name of ["en", "root"]) {
    const node = locales[name].map.get("calendar").map.get(calendar)?.map.get("intervalFormats")
    if (!node || node.type === "alias") continue
    for (const [skeleton, value] of node.map) {
      if (skeleton === "fallback") continue
      for (const [letter, pattern] of value.map) {
        if (!(letter in interval_fields)) continue
        if (!intervals.has(skeleton)) intervals.set(skeleton, new Array(9).fill(null))
        const slots = intervals.get(skeleton)
        if (slots[interval_fields[letter]] === null) slots[interval_fields[letter]] = pattern.list[0]
      }
    }
  }
  const table_length = 127
  const slots = new Array(table_length).fill(null)
  for (const skeleton of intervals.keys()) {
    const hash = icu_hash(skeleton) & 0x7fffffff
    let index = (hash ^ 0x4000000) % table_length
    const jump = (hash % (table_length - 1)) + 1
    while (slots[index] !== null) index = (index + jump) % table_length
    slots[index] = skeleton
  }
  const interval_order = slots.filter((skeleton) => skeleton !== null)
  return { patterns, available_formats, append_items, intervals, interval_order, interval_fallback }
}

function icu_hash(text) {
  let hash = 0
  const increment = Math.trunc((text.length - 32) / 32) + 1
  for (let index = 0; index < text.length; index += increment) hash = (Math.imul(hash, 37) + text.charCodeAt(index)) >>> 0
  return hash === 0 ? 1 : hash
}

const at_time = strings(["DateTimePatterns%atTime"])
if (at_time.length !== 4) fail("unexpected DateTimePatterns%atTime")
const gregorian_data = calendar_data("gregorian")
const iso8601_data = calendar_data("iso8601")

//
// Output.
//
const lines = []
const emit = (line) => lines.push(line)
const text = (value) => (value === null ? "null" : JSON.stringify(value))
const list = (values) => `.{ ${values.map(text).join(", ")} }`

emit("//")
emit("// English calendar data for Intl.DateTimeFormat, generated by scripts/gen-intl-date-data.mjs from")
emit("// ICU 78.3 locales/en.txt, locales/root.txt and misc/dayPeriods.txt. Do not edit by hand.")
emit("//")
emit("")
emit("// Month names: [format, stand-alone][abbreviated, wide, narrow][month].")
emit("pub const month_names = [2][3][12][]const u8{")
for (const context of month_names) emit(`    .{ ${context.map(list).join(", ")} },`)
emit("};")
emit("")
emit("// Weekday names, Sunday first: [format, stand-alone][abbreviated, wide, narrow, short][day].")
emit("pub const day_names = [2][4][7][]const u8{")
for (const context of day_names) emit(`    .{ ${context.map(list).join(", ")} },`)
emit("};")
emit("")
emit("// Era names: [abbreviated, wide, narrow][BC, AD].")
emit(`pub const era_names = [3][2][]const u8{ ${era_names.map(list).join(", ")} };`)
emit("")
emit("// AM and PM: [abbreviated, wide, narrow][AM, PM].")
emit(`pub const am_pm = [3][2][]const u8{ ${am_pm.map(list).join(", ")} };`)
emit("")
emit("// Day periods: [abbreviated, wide, narrow][midnight, noon, morning1, afternoon1, evening1, night1].")
emit(`pub const day_periods = [3][6]?[]const u8{ ${day_periods.map(list).join(", ")} };`)
emit("")
emit("// The day period each hour falls in, an index into day_periods' second dimension.")
emit(`pub const period_of_hour = [24]u8{ ${period_of_hour.join(", ")} };`)
emit(`pub const has_midnight = ${has_midnight};`)
emit(`pub const has_noon = ${has_noon};`)
emit("")
emit("// The standard patterns: time full, long, medium, short; date full, long, medium, short; the glue.")
emit(`pub const date_time_patterns = [9][]const u8{ ${gregorian_data.patterns.slice(0, 9).map(text).join(", ")} };`)
emit("")
emit("// How a date and a time join for each date style, full to short: {1} is the date, {0} the time.")
emit(`pub const at_time = [4][]const u8{ ${at_time.map(text).join(", ")} };`)
emit("")
emit("pub const Interval = struct { skeleton: []const u8, patterns: [9]?[]const u8 };")
emit("")

//
// Writes one calendar's patterns, available formats, append items and intervals, with `prefix`
// before each name.
//
function emit_calendar(prefix, data, title) {
  emit(`// ${title}: the standard patterns, time full, long, medium, short, then date full, long,`)
  emit("// medium, short. The glue between a date and a time is English's Gregorian glue in every calendar.")
  emit(`pub const ${prefix}patterns = [8][]const u8{ ${data.patterns.slice(0, 8).map(text).join(", ")} };`)
  emit("")
  emit(`// ${title}: availableFormats, in ICU's order: skeleton, pattern.`)
  emit(`pub const ${prefix}available_formats = [_][2][]const u8{`)
  for (const [skeleton, pattern] of data.available_formats) emit(`    .{ ${text(skeleton)}, ${text(pattern)} },`)
  emit("};")
  emit("")
  emit(`// ${title}: appendItems by DateTimePatternGenerator field (era, year, quarter, month, week of`)
  emit("// year, week of month, weekday, day of year, weekday in month, day, day period, hour, minute,")
  emit("// second, fraction, zone).")
  emit(`pub const ${prefix}append_items = [16]?[]const u8{`)
  for (const item of data.append_items) emit(`    ${text(item)},`)
  emit("};")
  emit("")
  emit(`// ${title}: intervalFormats in the order ICU's table of them iterates. Each entry's patterns are`)
  emit("// by the largest field that differs: era, year, month, day, AM/PM, hour, minute, second, millisecond.")
  emit(`pub const ${prefix}intervals = [_]Interval{`)
  for (const skeleton of data.interval_order) emit(`    .{ .skeleton = ${text(skeleton)}, .patterns = ${list(data.intervals.get(skeleton))} },`)
  emit("};")
  emit(`pub const ${prefix}interval_fallback = ${text(data.interval_fallback)};`)
  emit("")
}
emit_calendar("", gregorian_data, "Gregorian")
emit_calendar("iso8601_", iso8601_data, "ISO 8601")
writeFileSync(output, lines.join("\n"))
console.log(`wrote ${output}: ${gregorian_data.available_formats.length} Gregorian and ${iso8601_data.available_formats.length} ISO 8601 formats, ${gregorian_data.interval_order.length} and ${iso8601_data.interval_order.length} interval skeletons`)
