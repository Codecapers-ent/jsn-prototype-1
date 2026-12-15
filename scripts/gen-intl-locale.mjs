//
// Writes src/runtime/builtins/intl-locale-table.zig, the locale data jsn's language tags and
// Intl.Locale use: the language, script and region aliases that canonicalization replaces, the
// likely subtags that Intl.Locale.prototype.maximize and minimize add and remove, and the facts
// Intl.Locale's getters report for a region, a language or a script (calendars, hour cycles, time
// zones, week, numbering systems, collations, text direction). Node's own Intl is the source: the
// script asks it about every possible language, script and region code and keeps what it learns
// in the smallest form jsn's lookup rules reproduce, then checks those rules against node for every
// combination it probed. See gen-intl-locale.md.
//

import { writeFileSync } from "node:fs"

const output = process.argv[2] ?? "src/runtime/builtins/intl-locale-table.zig"
const letters = "abcdefghijklmnopqrstuvwxyz"

function canonical(tag) {
  try {
    return Intl.getCanonicalLocales(tag)[0]
  } catch {
    return null
  }
}

const maximized = new Map()
function maximize(tag) {
  let result = maximized.get(tag)
  if (result === undefined) {
    result = new Intl.Locale(tag).maximize()
    maximized.set(tag, result)
  }
  return result
}

function parts(locale) {
  return { language: locale.language, script: locale.script ?? "", region: locale.region ?? "" }
}

//
// Every two and three letter language code, every four letter script code and every two letter or
// three digit region code.
//
const language_codes = []
for (const a of letters) for (const b of letters) language_codes.push(a + b)
for (const a of letters) for (const b of letters) for (const c of letters) language_codes.push(a + b + c)
const script_codes = []
for (const a of letters) for (const b of letters) for (const c of letters) for (const d of letters) {
  script_codes.push(a.toUpperCase() + b + c + d)
}
const region_codes = []
for (const a of letters) for (const b of letters) region_codes.push((a + b).toUpperCase())
for (let number = 0; number < 1000; number++) region_codes.push(String(number).padStart(3, "0"))

//
// Aliases: the codes that canonicalization replaces.
//
const language_aliases = new Map()
for (const code of language_codes) {
  const result = canonical(code)
  if (result && result !== code) language_aliases.set(code, parts(new Intl.Locale(result)))
}
const script_aliases = new Map()
for (const code of script_codes) {
  const result = canonical("und-" + code)
  if (result && result !== "und-" + code) script_aliases.set(code, new Intl.Locale(result).script)
}
const canonical_languages = language_codes.filter((code) => canonical(code) === code)
//
// Languages that canonicalization keeps when they stand alone but replaces when anything follows
// them, as ICU does for bh and tw.
//
const subtag_language_aliases = new Map()
for (const code of canonical_languages) {
  const result = canonical(code + "-fonipa")
  if (result && result.split("-")[0] !== code) subtag_language_aliases.set(code, result.split("-")[0])
}
//
// Sign languages: sgn with a region becomes that region's sign language, and the region goes.
//
const sign_languages = new Map()
for (const code of region_codes) {
  const result = canonical("sgn-" + code)
  if (!result || result.startsWith("sgn")) continue
  if (result.includes("-")) throw new Error(`sgn-${code} becomes ${result}, more than a language`)
  sign_languages.set(code, result)
}
const region_aliases = new Map()
const canonical_regions = []
for (const code of region_codes) {
  const result = canonical("und-" + code)
  if (result === "und-" + code) canonical_regions.push(code)
  else if (result) region_aliases.set(code, [new Intl.Locale(result).region])
}

//
// Likely subtags, looked up as ICU does: language_script_region, language_region,
// language_script, then language; for a tag whose language is und, und_script_region,
// und_script, und_region, then und. A tag with a language other than und that matches nothing
// stays as it is, and so does one with a language, a script and a region.
//
const likely = new Map()
const key = (language, script, region) => `${language}_${script}_${region}`
const languages_with_data = []
for (const language of canonical_languages) {
  const result = parts(maximize(language))
  if (result.script === "" && result.region === "") continue
  likely.set(key(language, "", ""), result)
  languages_with_data.push(language)
}
likely.set(key("und", "", ""), parts(maximize("und")))

//
// A region alias with more than one replacement picks the likely region of the tag's language when
// it is one of them, else the first. The replacements are learned from one language for each
// likely region.
//
const language_for_region = new Map()
for (const language of languages_with_data) {
  const region = likely.get(key(language, "", "")).region
  if (!language_for_region.has(region)) language_for_region.set(region, language)
}
for (const [code, targets] of region_aliases) {
  for (const language of language_for_region.values()) {
    const region = new Intl.Locale(canonical(language + "-" + code)).region
    if (!targets.includes(region)) targets.push(region)
  }
}
const scripts_with_data = []
for (const script of script_codes) {
  if (script_aliases.has(script)) continue
  const result = parts(maximize("und-" + script))
  // An unknown script gets en and US; Latn gets them too, but is known.
  if (result.language === "en" && result.region === "US" && script !== "Latn") continue
  likely.set(key("und", script, ""), result)
  scripts_with_data.push(script)
}
for (const region of canonical_regions) {
  const result = parts(maximize("und-" + region))
  if (result.language === "en" && result.script === "Latn") continue
  likely.set(key("und", "", region), result)
}

function model_maximize(language, script, region) {
  if (language !== "und" && script !== "" && region !== "") return { language, script, region }
  const look_script = script === "Zzzz" ? "" : script
  const look_region = region === "ZZ" ? "" : region
  const candidates =
    language === "und"
      ? [
          [language, look_script, look_region],
          [language, look_script, ""],
          [language, "", look_region],
          [language, "", ""],
        ]
      : [
          [language, look_script, look_region],
          [language, "", look_region],
          [language, look_script, ""],
          [language, "", ""],
        ]
  for (const [l, s, r] of candidates) {
    const found = likely.get(key(l, s, r))
    if (found) {
      return {
        language: found.language,
        script: look_script || found.script,
        region: look_region || found.region,
      }
    }
  }
  return { language, script, region }
}

const same = (left, right) =>
  left.language === right.language && left.script === right.script && left.region === right.region

//
// The probes that teach the exceptions: every language with every country and every script, and
// und with every script and country.
//
const countries = canonical_regions.filter((region) => /^[A-Z]{2}$/.test(region) && region !== "ZZ")
const macro_regions = canonical_regions.filter((region) => /^\d{3}$/.test(region))
let probes = 0
function for_each_probe(visit) {
  for (const language of languages_with_data) {
    for (const region of countries) visit(language, "", region)
    for (const region of macro_regions) visit(language, "", region)
    for (const script of scripts_with_data) visit(language, script, "")
  }
  for (const script of scripts_with_data) {
    for (const region of countries) visit("und", script, region)
    for (const region of macro_regions) visit("und", script, region)
  }
}
const node_maximize = (language, script, region) =>
  parts(new Intl.Locale([language, script, region].filter((part) => part !== "").join("-")).maximize())
for_each_probe((language, script, region) => {
  probes++
  const expected = node_maximize(language, script, region)
  if (!same(model_maximize(language, script, region), expected)) likely.set(key(language, script, region), expected)
})

//
// Checks the lookup against every probe again, now that the exceptions are in.
//
let misses = 0
for (const [tag, expected] of maximized) {
  const locale = new Intl.Locale(tag)
  if (!same(model_maximize(locale.language, locale.script ?? "", locale.region ?? ""), parts(expected))) misses++
}
for_each_probe((language, script, region) => {
  if (!same(model_maximize(language, script, region), node_maximize(language, script, region))) misses++
})
if (misses > 0) throw new Error(`${misses} likely subtags differ from node`)

//
// Region data: the week, hour cycles, calendars and time zones. A tag without a region uses the
// region its likely subtags give, and a tag with none uses the world, 001.
//
const json = JSON.stringify
const region_facts = new Map()
for (const region of canonical_regions) {
  const locale = new Intl.Locale("und-" + region)
  region_facts.set(region, {
    week: locale.getWeekInfo(),
    hour_cycles: locale.getHourCycles(),
    calendars: locale.getCalendars(),
    time_zones: locale.getTimeZones() ?? [],
  })
}
const world = region_facts.get("001")
//
// The hour cycles a language other than und gets in a region, before exceptions: those of the
// region, except that the world (001, ZZ, or no region at all) gives such a language h23 though it
// gives und h12. intl-locale-data.zig's hour_cycles has the same rule.
//
function default_hour_cycles(region) {
  return region === "001" ? ["h23"] : region_facts.get(region).hour_cycles
}
for (const language of ["xyz", "aa"]) {
  for (const region of ["001", "ZZ"]) {
    const value = new Intl.Locale(language + "-" + region).getHourCycles()
    if (json(value) !== json(["h23"])) throw new Error(`${language}-${region} has hour cycles ${value}, not h23`)
  }
}
const hour_cycle_exceptions = new Map()
for (const language of Intl.DateTimeFormat.supportedLocalesOf(languages_with_data)) {
  for (const region of [...countries, ...macro_regions, "ZZ"]) {
    const value = new Intl.Locale(language + "-" + region).getHourCycles()
    const expected = region === "ZZ" ? ["h23"] : default_hour_cycles(region)
    if (json(value) !== json(expected)) hour_cycle_exceptions.set(`${language}_${region}`, value)
  }
}

//
// Language data: numbering systems and collations. ICU looks them up for the tag with its likely
// script added: a tag whose script is its language's likely script gets the language's values, and
// one with another script gets root's (latn, and emoji and eor), unless the language has data for
// that script, as zh has for Hant. A region can change them too, as MA does for ar. So each fact
// is the language's value, with exceptions for a language with a script, and for a language with
// a script and a region; intl-locale-data.zig's language_fact looks them up the same way.
//
const likely_script = (language) => likely.get(key(language, "", "")).script
function language_facts(read, root) {
  const defaults = new Map()
  for (const language of languages_with_data) {
    const value = json(read(language))
    if (value !== root) defaults.set(language, JSON.parse(value))
  }
  const rule = (language, script) =>
    script === "" || script === likely_script(language) ? json(defaults.get(language) ?? JSON.parse(root)) : root
  const exceptions = new Map()
  for (const language of languages_with_data) {
    for (const script of scripts_with_data) {
      const value = read(language + "-" + script)
      if (json(value) !== rule(language, script)) exceptions.set(key(language, script, ""), value)
    }
    for (const region of [...countries, ...macro_regions]) {
      const tag = language + "-" + region
      const script = new Intl.Locale(tag).maximize().script ?? ""
      const value = read(tag)
      const expected = exceptions.has(key(language, script, "")) ? json(exceptions.get(key(language, script, ""))) : rule(language, script)
      if (json(value) !== expected) exceptions.set(key(language, script, region), value)
    }
  }
  return { defaults, exceptions }
}
const numbering_facts = language_facts((tag) => new Intl.Locale(tag).getNumberingSystems(), json(["latn"]))
const collation_facts = language_facts((tag) => new Intl.Locale(tag).getCollations(), json(["emoji", "eor"]))
const numbering = numbering_facts.defaults
const numbering_exceptions = numbering_facts.exceptions
const collations = collation_facts.defaults
const collation_exceptions = collation_facts.exceptions
const rtl_scripts = scripts_with_data.filter((script) => new Intl.Locale("und-" + script).getTextInfo().direction === "rtl")

//
// Encodings: a language as base 27 letters, a region as base 27 letters or 1000 and its number,
// a script as its index in `scripts`, plus one.
//
const encode_language = (code) => [...code].reduce((total, letter) => total * 27 + letter.charCodeAt(0) - 96, 0)
const encode_region = (code) =>
  /^\d/.test(code) ? 1000 + Number(code) : [...code].reduce((total, letter) => total * 27 + letter.charCodeAt(0) - 64, 0)
const scripts = [...new Set([...scripts_with_data, ...[...likely.values()].map((value) => value.script), ...script_aliases.values()])]
  .filter((script) => script !== "")
  .sort()
for (const [, value] of language_aliases) if (value.script && !scripts.includes(value.script)) scripts.push(value.script)
scripts.sort()
const encode_script = (code) => {
  if (code === "") return 0
  const index = scripts.indexOf(code)
  if (index < 0) throw new Error(`unknown script ${code}`)
  return index + 1
}
const packed_key = (language, script, region) =>
  (BigInt(encode_language(language === "und" ? "" : language)) << 32n) | (BigInt(encode_script(script)) << 16n) | BigInt(region ? encode_region(region) : 0)

const lines = []
const text_parts = []
let text_length = 0
const text_index = new Map()
function text(value) {
  if (text_index.has(value)) return text_index.get(value)
  const bytes = Buffer.byteLength(value)
  const entry = `.{ .start = ${text_length}, .length = ${bytes} }`
  text_parts.push(value)
  text_length += bytes
  text_index.set(value, entry)
  return entry
}
function numbers(name, type, values) {
  lines.push(`pub const ${name} = [_]${type}{`)
  for (let index = 0; index < values.length; index += 16) {
    lines.push("    " + values.slice(index, index + 16).join(", ") + ",")
  }
  lines.push("};")
  lines.push("")
}

lines.push("//")
lines.push(`// Locale data for language tags and Intl.Locale, generated by scripts/gen-intl-locale.mjs from`)
lines.push(`// node ${process.version} (ICU ${process.versions.icu}, CLDR ${process.versions.cldr}). Do not edit by hand.`)
lines.push("//")
lines.push("// A language is encoded as its letters in base 27 (a is 1), with 0 for und. A region is encoded")
lines.push("// as its letters in base 27 (A is 1), or 1000 and its number. A script is its index in")
lines.push("// `scripts` plus one, with 0 for none. A key packs a language, a script and a region as")
lines.push("// language << 32 | script << 16 | region. Every key list is sorted, for a binary search, and the")
lines.push("// tables hold no pointers, so they need no relocations in the runtime image.")
lines.push("//")
lines.push("")
lines.push("//")
lines.push("// A piece of `text`: `length` bytes from `start`.")
lines.push("//")
lines.push("pub const Text = struct { start: u16, length: u16 };")
lines.push("")
lines.push(`pub const scripts = [_][4]u8{`)
for (let index = 0; index < scripts.length; index += 8) {
  lines.push("    " + scripts.slice(index, index + 8).map((script) => `"${script}".*`).join(", ") + ",")
}
lines.push("};")
lines.push("")
lines.push("//")
lines.push("// The scripts written right to left.")
lines.push("//")
numbers("rtl_scripts", "u8", rtl_scripts.map(encode_script).sort((a, b) => a - b))

lines.push("//")
lines.push("// Language aliases: the language, and the script and region it adds when the tag has none.")
lines.push("//")
const language_alias_entries = [...language_aliases].sort((a, b) => encode_language(a[0]) - encode_language(b[0]))
numbers("language_alias_keys", "u16", language_alias_entries.map(([code]) => encode_language(code)))
numbers("language_alias_languages", "u16", language_alias_entries.map(([, value]) => encode_language(value.language)))
numbers("language_alias_scripts", "u8", language_alias_entries.map(([, value]) => encode_script(value.script)))
numbers("language_alias_regions", "u16", language_alias_entries.map(([, value]) => (value.region ? encode_region(value.region) : 0)))

lines.push("//")
lines.push("// Languages replaced only when a subtag follows them, and sign languages by region.")
lines.push("//")
const subtag_alias_entries = [...subtag_language_aliases].sort((a, b) => encode_language(a[0]) - encode_language(b[0]))
numbers("subtag_language_alias_keys", "u16", subtag_alias_entries.map(([code]) => encode_language(code)))
numbers("subtag_language_alias_languages", "u16", subtag_alias_entries.map(([, value]) => encode_language(value)))
const sign_entries = [...sign_languages].sort((a, b) => encode_region(a[0]) - encode_region(b[0]))
numbers("sign_language_regions", "u16", sign_entries.map(([region]) => encode_region(region)))
numbers("sign_languages", "u16", sign_entries.map(([, language]) => encode_language(language)))

lines.push("//")
lines.push("// Script aliases.")
lines.push("//")
const script_alias_entries = [...script_aliases].sort((a, b) => (a[0] < b[0] ? -1 : 1))
lines.push(`pub const script_aliases = [_]struct { from: [4]u8, to: [4]u8 }{`)
for (const [from, to] of script_alias_entries) lines.push(`    .{ .from = "${from}".*, .to = "${to}".* },`)
lines.push("};")
lines.push("")

lines.push("//")
lines.push("// Region aliases: `region_alias_counts` replacements from `region_alias_firsts` in")
lines.push("// `region_alias_targets`. With more than one, the tag's language's likely region wins when it is")
lines.push("// one of them, else the first.")
lines.push("//")
const region_alias_entries = [...region_aliases].sort((a, b) => encode_region(a[0]) - encode_region(b[0]))
const targets = []
numbers("region_alias_keys", "u16", region_alias_entries.map(([code]) => encode_region(code)))
numbers(
  "region_alias_firsts",
  "u16",
  region_alias_entries.map(([, list]) => {
    const first = targets.length
    targets.push(...list.map(encode_region))
    return first
  }),
)
numbers("region_alias_counts", "u8", region_alias_entries.map(([, list]) => list.length))
numbers("region_alias_targets", "u16", targets)

lines.push("//")
lines.push("// Likely subtags of a language alone that keep the language: its script and region.")
lines.push("//")
const language_entries = languages_with_data
  .filter((language) => likely.get(key(language, "", "")).language === language)
  .map((language) => [encode_language(language), likely.get(key(language, "", ""))])
  .sort((a, b) => a[0] - b[0])
numbers("likely_language_keys", "u16", language_entries.map(([code]) => code))
numbers("likely_language_scripts", "u8", language_entries.map(([, value]) => encode_script(value.script)))
numbers("likely_language_regions", "u16", language_entries.map(([, value]) => encode_region(value.region)))

lines.push("//")
lines.push("// Every other likely subtags key: und alone, und with a script or a region, a language whose likely")
lines.push("// subtags replace it, and a language with a script or a region whose likely subtags differ from")
lines.push("// the language's own.")
lines.push("//")
const other_entries = [...likely]
  .map(([text_key, value]) => {
    const [language, script, region] = text_key.split("_")
    return { language, script, region, value }
  })
  .filter((entry) => entry.language === "und" || entry.script !== "" || entry.region !== "" || entry.value.language !== entry.language)
  .map((entry) => [packed_key(entry.language, entry.script, entry.region), entry.value])
  .sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
numbers("likely_other_keys", "u64", other_entries.map(([packed]) => packed.toString()))
numbers("likely_other_languages", "u16", other_entries.map(([, value]) => encode_language(value.language)))
numbers("likely_other_scripts", "u8", other_entries.map(([, value]) => encode_script(value.script)))
numbers("likely_other_regions", "u16", other_entries.map(([, value]) => encode_region(value.region)))

lines.push("//")
lines.push("// The facts of a region: its week (first day 1 to 7 for Monday to Sunday, and the weekend days as")
lines.push("// bits 1 to 7), its hour cycles, calendars and time zones as comma separated text.")
lines.push("//")
lines.push("pub const RegionFacts = struct { first_day: u8, weekend: u8, hour_cycles: Text, calendars: Text, time_zones: Text };")
lines.push("")
const facts_entry = (facts) => {
  const weekend = facts.week.weekend.reduce((bits, day) => bits | (1 << day), 0)
  return `.{ .first_day = ${facts.week.firstDay}, .weekend = ${weekend}, .hour_cycles = ${text(facts.hour_cycles.join(","))}, .calendars = ${text(facts.calendars.join(","))}, .time_zones = ${text(facts.time_zones.join(","))} }`
}
lines.push(`pub const world_facts: RegionFacts = ${facts_entry(world)};`)
lines.push("")
const region_entries = [...region_facts]
  .filter(([region, facts]) => region !== "001" && json(facts) !== json({ ...world, time_zones: [] }))
  .sort((a, b) => encode_region(a[0]) - encode_region(b[0]))
numbers("region_fact_keys", "u16", region_entries.map(([region]) => encode_region(region)))
lines.push("pub const region_facts = [_]RegionFacts{")
for (const [, facts] of region_entries) lines.push(`    ${facts_entry(facts)},`)
lines.push("};")
lines.push("")

lines.push("//")
lines.push("// Hour cycles of a language in a region that differ from the region's: keys language << 16 |")
lines.push("// region.")
lines.push("//")
const hour_entries = [...hour_cycle_exceptions]
  .map(([text_key, value]) => {
    const [language, region] = text_key.split("_")
    return [encode_language(language) * 65536 + encode_region(region), value]
  })
  .sort((a, b) => a[0] - b[0])
numbers("hour_cycle_exception_keys", "u32", hour_entries.map(([packed]) => packed))
lines.push("pub const hour_cycle_exceptions = [_]Text{")
for (const [, value] of hour_entries) lines.push(`    ${text(value.join(","))},`)
lines.push("};")
lines.push("")

lines.push("//")
lines.push("// Numbering systems and collations of a language that differ from latn and emoji,eor, and the")
lines.push("// numbering systems of a language with a script or a region that differ from the language's.")
lines.push("//")
const numbering_entries = [...numbering].map(([language, value]) => [encode_language(language), value]).sort((a, b) => a[0] - b[0])
numbers("numbering_keys", "u16", numbering_entries.map(([code]) => code))
lines.push("pub const numbering_systems = [_]Text{")
for (const [, value] of numbering_entries) lines.push(`    ${text(value.join(","))},`)
lines.push("};")
lines.push("")
const numbering_exception_entries = [...numbering_exceptions]
  .map(([text_key, value]) => {
    const [language, script, region] = text_key.split("_")
    return [packed_key(language, script, region), value]
  })
  .sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
numbers("numbering_exception_keys", "u64", numbering_exception_entries.map(([packed]) => packed.toString()))
lines.push("pub const numbering_exceptions = [_]Text{")
for (const [, value] of numbering_exception_entries) lines.push(`    ${text(value.join(","))},`)
lines.push("};")
lines.push("")
const collation_entries = [...collations].map(([language, value]) => [encode_language(language), value]).sort((a, b) => a[0] - b[0])
numbers("collation_keys", "u16", collation_entries.map(([code]) => code))
lines.push("pub const collations = [_]Text{")
for (const [, value] of collation_entries) lines.push(`    ${text(value.join(","))},`)
lines.push("};")
lines.push("")
const collation_exception_entries = [...collation_exceptions]
  .map(([text_key, value]) => {
    const [language, script, region] = text_key.split("_")
    return [packed_key(language, script, region), value]
  })
  .sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
numbers("collation_exception_keys", "u64", collation_exception_entries.map(([packed]) => packed.toString()))
lines.push("pub const collation_exceptions = [_]Text{")
for (const [, value] of collation_exception_entries) lines.push(`    ${text(value.join(","))},`)
lines.push("};")
lines.push("")

lines.push("pub const text =")
const all_text = text_parts.join("")
for (let index = 0; index < all_text.length; index += 80) {
  lines.push(`    ${json(all_text.slice(index, index + 80))}${index + 80 < all_text.length ? " ++" : ";"}`)
}
writeFileSync(output, lines.join("\n") + "\n")
console.log(
  `Wrote ${language_aliases.size} language, ${script_aliases.size} script and ${region_aliases.size} region aliases, ` +
    `${likely.size} likely subtags keys from ${probes} probes, ${region_entries.length + 1} regions and ` +
    `${hour_entries.length + numbering.size + numbering_exceptions.size + collations.size} language facts to ${output}.`,
)
