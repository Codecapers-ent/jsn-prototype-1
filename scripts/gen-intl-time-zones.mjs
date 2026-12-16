//
// Writes src/runtime/builtins/intl-time-zone-table.zig, the time-zone data Intl.DateTimeFormat
// uses: every zone's transitions and final daylight-saving rule from ICU's zoneinfo64.txt, the
// metazones from ICU's metaZones.txt, and the English zone names from ICU's zone/en.txt and
// zone/root.txt. Node's own Intl gives the IDs it accepts and the ID each one resolves to, and
// the English country names. See gen-intl-time-zones.md.
//

import { readFileSync, writeFileSync } from "node:fs"
import { parse_icu } from "./icu-resource.mjs"

const [zoneinfo_path, metazones_path, en_path, root_path] = process.argv.slice(2, 6)
const output = process.argv[6] ?? "src/runtime/builtins/intl-time-zone-table.zig"
if (!root_path) {
  console.error("usage: node scripts/gen-intl-time-zones.mjs <zoneinfo64.txt> <metaZones.txt> <zone/en.txt> <zone/root.txt> [output]")
  process.exit(2)
}

function fail(message) {
  console.error(message)
  process.exit(1)
}

const zoneinfo = parse_icu(readFileSync(zoneinfo_path, "utf8")).root
const metazones_file = parse_icu(readFileSync(metazones_path, "utf8")).root
const en = parse_icu(readFileSync(en_path, "utf8")).root.map.get("zoneStrings")
const root = parse_icu(readFileSync(root_path, "utf8")).root.map.get("zoneStrings")
const tz_version = zoneinfo.map.get("TZVersion").list[0]
if (tz_version !== process.versions.tz) fail(`zoneinfo64.txt is tz ${tz_version}, node has ${process.versions.tz}`)

//
// The string pool. Each piece is found again if it was already added.
//
let pool = ""
const pool_index = new Map()
function text(value) {
  if (value === undefined || value === null || value === "") return { start: 0, length: 0 }
  const bytes = Buffer.byteLength(value, "utf8")
  if (bytes > 255) fail(`text too long: ${value}`)
  if (!pool_index.has(value)) {
    pool_index.set(value, Buffer.byteLength(pool, "utf8"))
    pool += value
  }
  return { start: pool_index.get(value), length: bytes }
}

//
// Zones: ICU's list of names, each a table of data or the index of the name it shares data with.
//
const names = zoneinfo.map.get("Names").list
const zone_items = zoneinfo.map.get("Zones").list
const regions = zoneinfo.map.get("Regions").list
const rules_table = zoneinfo.map.get("Rules").map
if (names.length !== zone_items.length || names.length !== regions.length) fail("zoneinfo64 lists differ in length")
function data_index_of(index) {
  let item = zone_items[index]
  while (item.map.size === 0) {
    index = item.list[0]
    item = zone_items[index]
  }
  return index
}

const rule_names = []
const zone_data = []
const data_of_name = new Map()
const wide_seconds = []
const seconds32 = []
const type_map = []
const type_offsets = []
function zone_data_for(index) {
  if (data_of_name.has(index)) return data_of_name.get(index)
  const table = zone_items[index].map
  const list = (key) => (table.has(key) ? table.get(key).list : [])
  const pre = list("transPre32")
  const trans = list("trans")
  const post = list("transPost32")
  const pairs = (values) => {
    const out = []
    for (let at = 0; at < values.length; at += 2) {
      out.push((BigInt(values[at]) << 32n) | BigInt(values[at + 1] >>> 0))
    }
    return out
  }
  const pre_seconds = pairs(pre)
  const post_seconds = pairs(post)
  const offsets = list("typeOffsets")
  const map_hex = list("typeMap")[0] ?? ""
  const count = pre_seconds.length + trans.length + post_seconds.length
  if (map_hex.length !== count * 2) fail(`typeMap of ${names[index]} does not match its transitions`)
  let final_rule = 255
  let final_raw = 0
  let final_year = 0
  if (table.has("finalRule")) {
    const rule = list("finalRule")[0]
    if (!rule_names.includes(rule)) rule_names.push(rule)
    final_rule = rule_names.indexOf(rule)
    final_raw = list("finalRaw")[0]
    final_year = list("finalYear")[0]
  }
  const record = {
    wide_start: wide_seconds.length,
    pre_count: pre_seconds.length,
    start32: seconds32.length,
    count32: trans.length,
    post_count: post_seconds.length,
    map_start: type_map.length,
    type_start: type_offsets.length,
    type_count: offsets.length / 2,
    final_rule,
    final_raw,
    final_year,
  }
  wide_seconds.push(...pre_seconds, ...post_seconds)
  seconds32.push(...trans)
  for (let at = 0; at < map_hex.length; at += 2) type_map.push(parseInt(map_hex.slice(at, at + 2), 16))
  for (let at = 0; at < offsets.length; at += 2) type_offsets.push([offsets[at], offsets[at + 1]])
  const data = zone_data.length
  zone_data.push(record)
  data_of_name.set(index, data)
  return data
}

//
// IDs: every name node accepts, the ID node resolves it to, and the zone ICU names it by. They
// differ only for UTC: V8 resolves both Etc/UTC and Etc/GMT (and their aliases) to "UTC", but
// names "Greenwich", "GMT0" and the like after Etc/GMT ("Greenwich Mean Time").
//
const resolved_of = new Map()
const icu_of = new Map()
const utc_names = new Intl.DateTimeFormat("en", { timeZone: "UTC", timeZoneName: "long" }).format(0)
for (const name of names) {
  let resolved
  try {
    resolved = new Intl.DateTimeFormat("en", { timeZone: name }).resolvedOptions().timeZone
  } catch {
    continue
  }
  resolved_of.set(name, resolved)
  let icu = resolved
  if (resolved === "UTC") {
    const long = new Intl.DateTimeFormat("en", { timeZone: name, timeZoneName: "long" }).format(0)
    icu = long === utc_names ? "Etc/UTC" : "Etc/GMT"
  }
  icu_of.set(name, icu)
}
const supported = Intl.supportedValuesOf("timeZone")
for (const id of supported) if (resolved_of.get(id) !== id) fail(`supported ${id} is not its own canonical ID`)
const resolved_of_icu = new Map([...icu_of].map(([name, icu]) => [icu, resolved_of.get(name)]))
const index_of_name = new Map(names.map((name, index) => [name, index]))

//
// Metazones.
//
const metazone_names = []
const metazone_index = (name) => {
  if (!metazone_names.includes(name)) metazone_names.push(name)
  return metazone_names.indexOf(name)
}
const map_timezones = metazones_file.map.get("mapTimezones").map
const metazone_info = metazones_file.map.get("metazoneInfo").map
const primary_zones = metazones_file.map.get("primaryZones").map
function parse_date(value) {
  const match = /^(\d{4})-(\d\d)-(\d\d)(?: (\d\d):(\d\d))?$/.exec(value)
  if (!match) fail(`bad metazone date ${value}`)
  return Date.UTC(+match[1], +match[2] - 1, +match[3], +(match[4] ?? 0), +(match[5] ?? 0))
}

//
// Names, English over root.
//
function zone_strings(key) {
  const merged = {}
  for (const table of [root, en]) {
    const entry = table.map.get(key)
    if (!entry) continue
    for (const [field, value] of entry.map) merged[field] = value.list[0]
  }
  return merged
}
const name_fields = ["ls", "ld", "lg", "ss", "sd", "sg"]
function exemplar_city(cldr) {
  const strings = zone_strings(cldr.replaceAll("/", ":"))
  if (strings.ec) return strings.ec
  if (cldr.startsWith("Etc/") || cldr.startsWith("SystemV/") || cldr.indexOf("Riyadh8") > 0) return ""
  const separator = cldr.lastIndexOf("/")
  if (separator > 0 && separator + 1 < cldr.length) return cldr.slice(separator + 1).replaceAll("_", " ")
  return ""
}
const region_names = new Intl.DisplayNames("en", { type: "region" })

//
// Canonical zones.
//
const canonical_ids = [...new Set(icu_of.values())].sort()
const canonical_index = new Map(canonical_ids.map((id, index) => [id, index]))
const location_zones_per_region = new Map()
for (const id of canonical_ids) {
  const region = regions[index_of_name.get(id)]
  if (region === "001" || resolved_of_icu.get(id) !== id) continue
  location_zones_per_region.set(region, (location_zones_per_region.get(region) ?? 0) + 1)
}
const metazone_spans = []
const canonical_zones = canonical_ids.map((cldr) => {
  const id = resolved_of_icu.get(cldr)
  const name_index = index_of_name.get(cldr)
  if (name_index === undefined) fail(`no zone data for ${cldr}`)
  const region = regions[name_index]
  const country = region === "001" ? "" : region
  const strings = zone_strings(cldr.replaceAll("/", ":"))
  const city = exemplar_city(cldr)
  let country_name = ""
  let location = ""
  if (country) {
    country_name = region_names.of(country)
    const primary_entry = primary_zones.get(country)
    const primary = location_zones_per_region.get(country) === 1 ||
      (primary_entry !== undefined && primary_entry.list[0] === cldr)
    location = `${primary ? country_name : city} Time`
  }
  const spans_start = metazone_spans.length
  const info = metazone_info.get(cldr.replaceAll("/", ":"))
  if (info) {
    for (const item of info.list) {
      const [metazone, from = "1970-01-01 00:00", to = "9999-12-31 23:59"] = item.list
      metazone_spans.push({ metazone: metazone_index(metazone), from: parse_date(from), to: parse_date(to) })
    }
  }
  return {
    id: text(id),
    data: zone_data_for(data_index_of(name_index)),
    region: country,
    names: name_fields.map((field) => text(strings[field])),
    exemplar: text(city),
    country: text(country_name),
    location: text(location),
    spans_start,
    spans_count: metazone_spans.length - spans_start,
  }
})

const metazones = metazone_names.map((name) => {
  const strings = zone_strings(`meta:${name}`)
  const map = map_timezones.get(name)
  if (!map) fail(`metazone ${name} has no golden zones`)
  const golden = (region) => {
    const entry = map.map.get(region) ?? map.map.get("001")
    const index = canonical_index.get(icu_of.get(entry.list[0]))
    if (index === undefined) fail(`golden zone ${entry.list[0]} of ${name} is unknown`)
    return index
  }
  return { name: text(name), names: name_fields.map((field) => text(strings[field])), world: golden("001"), us: golden("US") }
})
const metazone_regions = []
metazone_names.forEach((name, metazone) => {
  for (const [region, entry] of map_timezones.get(name).map) {
    if (region === "001") continue
    const zone = canonical_index.get(icu_of.get(entry.list[0]))
    if (zone === undefined) fail(`zone ${entry.list[0]} of ${name} is unknown`)
    metazone_regions.push({ metazone, region, zone })
  }
})

//
// The IDs, sorted by their lower-case form for a case-insensitive binary search.
//
const ids = [...icu_of.keys()].map((name) => ({ name, key: name.toLowerCase(), canonical: canonical_index.get(icu_of.get(name)) }))
ids.sort((left, right) => (left.key < right.key ? -1 : left.key > right.key ? 1 : 0))
for (let at = 1; at < ids.length; at += 1) if (ids[at].key === ids[at - 1].key) fail(`IDs ${ids[at].name} differ only in case`)

//
// Rules: ICU's SimpleTimeZone fields, times in seconds.
//
const rules = rule_names.map((name) => {
  const values = rules_table.get(name).list
  if (values.length !== 11) fail(`rule ${name} has ${values.length} fields`)
  return values
})

//
// Output.
//
const lines = []
const emit = (line) => lines.push(line)
const t = (piece) => `.{ .start = ${piece.start}, .length = ${piece.length} }`
const region_literal = (region) => (region ? `"${region}".*` : `"  ".*`)
emit("//")
emit("// Time-zone data for Intl.DateTimeFormat, generated by scripts/gen-intl-time-zones.mjs from")
emit(`// ICU ${process.versions.icu} zoneinfo64.txt (tz ${tz_version}), metaZones.txt and the English zone names,`)
emit(`// with node ${process.version} for the IDs it accepts. Do not edit by hand.`)
emit("//")
emit("")
emit("//")
emit("// A piece of `text`: `length` bytes of UTF-8 from `start`. The tables hold no pointers, so")
emit("// they need no relocations in the runtime image.")
emit("//")
emit("pub const Text = struct { start: u32, length: u8 };")
emit("")
emit("//")
emit("// A daylight-saving rule, ICU's SimpleTimeZone fields in its encoded form: months 0-11, a day")
emit("// and day of week whose signs pick the mode, times in seconds with a mode (0 wall, 1 standard,")
emit("// 2 UTC), and the saving in seconds.")
emit("//")
emit("pub const Rule = struct {")
emit("    start_month: i8,")
emit("    start_day: i8,")
emit("    start_day_of_week: i8,")
emit("    start_time: i32,")
emit("    start_time_mode: u8,")
emit("    end_month: i8,")
emit("    end_day: i8,")
emit("    end_day_of_week: i8,")
emit("    end_time: i32,")
emit("    end_time_mode: u8,")
emit("    savings: i32,")
emit("};")
emit("")
emit("pub const rules = [_]Rule{")
for (const v of rules) {
  emit(`    .{ .start_month = ${v[0]}, .start_day = ${v[1]}, .start_day_of_week = ${v[2]}, .start_time = ${v[3]}, .start_time_mode = ${v[4]}, .end_month = ${v[5]}, .end_day = ${v[6]}, .end_day_of_week = ${v[7]}, .end_time = ${v[8]}, .end_time_mode = ${v[9]}, .savings = ${v[10]} },`)
}
emit("};")
emit("")
emit("//")
emit("// A zone's data: its transitions (seconds since the epoch, those before 1901 and after 2038 in")
emit("// `wide_seconds`, the rest in `seconds32`), the type each transition starts (`type_map`, an")
emit("// index into the zone's `type_offsets`, whose first type is the one before any transition),")
emit("// and the rule that takes over from 1 January of `final_year`, UTC (`final_rule` 255: none).")
emit("//")
emit("pub const ZoneData = struct {")
emit("    wide_start: u16,")
emit("    pre_count: u16,")
emit("    start32: u16,")
emit("    count32: u16,")
emit("    post_count: u16,")
emit("    map_start: u16,")
emit("    type_start: u16,")
emit("    type_count: u8,")
emit("    final_rule: u8,")
emit("    final_raw: i32,")
emit("    final_year: i32,")
emit("};")
emit("")
emit("pub const zone_data = [_]ZoneData{")
for (const z of zone_data) {
  emit(`    .{ .wide_start = ${z.wide_start}, .pre_count = ${z.pre_count}, .start32 = ${z.start32}, .count32 = ${z.count32}, .post_count = ${z.post_count}, .map_start = ${z.map_start}, .type_start = ${z.type_start}, .type_count = ${z.type_count}, .final_rule = ${z.final_rule}, .final_raw = ${z.final_raw}, .final_year = ${z.final_year} },`)
}
emit("};")
emit("")
function numbers(name, type, values, per_line) {
  emit(`pub const ${name} = [_]${type}{`)
  for (let at = 0; at < values.length; at += per_line) emit(`    ${values.slice(at, at + per_line).join(", ")},`)
  emit("};")
  emit("")
}
numbers("wide_seconds", "i64", wide_seconds.map(String), 8)
numbers("seconds32", "i32", seconds32.map(String), 10)
numbers("type_map", "u8", type_map.map(String), 32)
emit("// Each type's raw offset and daylight saving, in seconds.")
numbers("type_offsets", "[2]i32", type_offsets.map((pair) => `.{ ${pair[0]}, ${pair[1]} }`), 8)
emit("//")
emit("// A zone as ICU names it: the ID node resolves it to, its data, its region (two spaces for none), its own English")
emit("// names (long standard, long daylight, long generic, short standard, short daylight, short")
emit("// generic; empty when it has none), its exemplar city, its country's name, its generic location")
emit("// name, and its metazones (`spans_count` spans from `spans_start`). Sorted by ICU's ID.")
emit("//")
emit("pub const Zone = struct {")
emit("    id: Text,")
emit("    data: u16,")
emit("    region: [2]u8,")
emit("    names: [6]Text,")
emit("    exemplar: Text,")
emit("    country: Text,")
emit("    location: Text,")
emit("    spans_start: u16,")
emit("    spans_count: u8,")
emit("};")
emit("")
emit("pub const zones = [_]Zone{")
for (const z of canonical_zones) {
  emit(`    .{ .id = ${t(z.id)}, .data = ${z.data}, .region = ${region_literal(z.region)}, .names = .{ ${z.names.map(t).join(", ")} }, .exemplar = ${t(z.exemplar)}, .country = ${t(z.country)}, .location = ${t(z.location)}, .spans_start = ${z.spans_start}, .spans_count = ${z.spans_count} },`)
}
emit("};")
emit("")
emit("//")
emit("// A span of time, in milliseconds since the epoch, from (inclusive) to (exclusive), in which a")
emit("// zone uses a metazone.")
emit("//")
emit("pub const Span = struct { metazone: u8, from: i64, to: i64 };")
emit("")
emit("pub const spans = [_]Span{")
for (const s of metazone_spans) emit(`    .{ .metazone = ${s.metazone}, .from = ${s.from}, .to = ${s.to} },`)
emit("};")
emit("")
emit("//")
emit("// A metazone: its name, its English names in the order of Zone's, and its golden zones (indexes")
emit("// into `zones`) for the world and for the United States.")
emit("//")
emit("pub const Metazone = struct { name: Text, names: [6]Text, world: u16, us: u16 };")
emit("")
emit("pub const metazones = [_]Metazone{")
for (const m of metazones) emit(`    .{ .name = ${t(m.name)}, .names = .{ ${m.names.map(t).join(", ")} }, .world = ${m.world}, .us = ${m.us} },`)
emit("};")
emit("")
emit("// A metazone's golden zone in one region, other than the world's.")
emit("pub const MetazoneRegion = struct { metazone: u8, region: [2]u8, zone: u16 };")
emit("")
emit("pub const metazone_regions = [_]MetazoneRegion{")
for (const r of metazone_regions) emit(`    .{ .metazone = ${r.metazone}, .region = "${r.region}".*, .zone = ${r.zone} },`)
emit("};")
emit("")
emit("//")
emit("// Every ID node accepts, sorted by its lower-case form, and the zone (an index into `zones`) it")
emit("// resolves to.")
emit("//")
emit("pub const Id = struct { name: Text, zone: u16 };")
emit("")
emit("pub const ids = [_]Id{")
for (const id of ids) emit(`    .{ .name = ${t(text(id.name))}, .zone = ${id.canonical} },`)
emit("};")
emit("")
emit("//")
emit("// The IDs Intl.supportedValuesOf(\"timeZone\") lists, as indexes into `zones`.")
emit("//")
numbers("supported", "u16", supported.map((id) => String(canonical_index.get(icu_of.get(id)))), 16)
emit("// The zone ICU uses for an offset of zero, Etc/GMT.")
emit(`pub const gmt_zone: u16 = ${canonical_index.get("Etc/GMT")};`)
emit("")
emit("pub const text =")
const chunk = 100
const pool_text = pool
for (let at = 0; at < pool_text.length; at += chunk) {
  emit(`    ${JSON.stringify(pool_text.slice(at, at + chunk))}${at + chunk >= pool_text.length ? ";" : " ++"}`)
}
emit("")
emit("pub fn text_of(piece: Text) []const u8 {")
emit("    return text[piece.start..][0..piece.length];")
emit("}")
writeFileSync(output, lines.join("\n") + "\n")
console.log(`wrote ${output}: ${zone_data.length} zone data, ${seconds32.length + wide_seconds.length} transitions, ${canonical_zones.length} zones, ${ids.length} IDs, ${metazones.length} metazones, ${Buffer.byteLength(pool, "utf8")} bytes of text`)
