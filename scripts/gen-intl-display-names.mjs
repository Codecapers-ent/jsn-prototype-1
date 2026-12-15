//
// Writes src/runtime/builtins/intl-display-names-table.zig, the English names Intl.DisplayNames
// gives languages, dialects, regions, scripts, variants and calendars. Node's own Intl for "en"
// is the source, and CLDR's English data only lists the dialect, variant and calendar keys to
// ask node about. See gen-intl-display-names.md.
//

import { readFileSync, writeFileSync } from "node:fs"

const cldr_path = process.argv[2]
const output = process.argv[3] ?? "src/runtime/builtins/intl-display-names-table.zig"
if (!cldr_path) {
  console.error("usage: node scripts/gen-intl-display-names.mjs <cldr common/main/en.xml> [output]")
  process.exit(2)
}
const cldr = readFileSync(cldr_path, "utf8")

const names = (options) => new Intl.DisplayNames("en", { fallback: "none", ...options })
const quote = (text) => JSON.stringify(text)
const lower = "abcdefghijklmnopqrstuvwxyz"
const upper = lower.toUpperCase()
const by_code = (left, right) => (left.code < right.code ? -1 : left.code > right.code ? 1 : 0)

function fail(message) {
  console.error(message)
  process.exit(1)
}

//
// Languages: every canonical two or three letter code node names. A code node canonicalizes to
// another, such as "in" for "id", is named through the code it becomes.
//
const language_long = names({ type: "language", languageDisplay: "standard" })
const language_short = names({ type: "language", languageDisplay: "standard", style: "short" })
const language_narrow = names({ type: "language", languageDisplay: "standard", style: "narrow" })
const languages = []
for (const first of lower) {
  for (const second of lower) {
    for (const code of [first + second, ...[...lower].map((third) => first + second + third)]) {
      if (Intl.getCanonicalLocales(code)[0] !== code) continue
      const long = language_long.of(code)
      if (long === undefined) continue
      const short = language_short.of(code)
      if (language_narrow.of(code) !== short) fail(`narrow and short differ for ${code}`)
      languages.push({ code, long, short })
    }
  }
}

//
// Regions: every two letter and three digit code node names, as written.
//
const region_long = names({ type: "region" })
const region_short = names({ type: "region", style: "short" })
const region_narrow = names({ type: "region", style: "narrow" })
const region_codes = []
for (const first of upper) for (const second of upper) region_codes.push(first + second)
for (let number = 0; number < 1000; number += 1) region_codes.push(String(number).padStart(3, "0"))
const regions = []
for (const code of region_codes) {
  const long = region_long.of(code)
  if (long === undefined) continue
  const short = region_short.of(code)
  if (region_narrow.of(code) !== short) fail(`narrow and short differ for region ${code}`)
  regions.push({ code, long, short })
}

//
// Scripts: every four letter code in title case that node names.
//
const script_long = names({ type: "script" })
const script_short = names({ type: "script", style: "short" })
const script_narrow = names({ type: "script", style: "narrow" })
const scripts = []
for (const first of upper) {
  for (const second of lower) {
    for (const third of lower) {
      for (const fourth of lower) {
        const code = first + second + third + fourth
        const long = script_long.of(code)
        if (long === undefined) continue
        const short = script_short.of(code)
        if (script_narrow.of(code) !== short) fail(`narrow and short differ for script ${code}`)
        scripts.push({ code, long, short })
      }
    }
  }
}

//
// Inside a language's name, a region or script is named as it is alone, with its parentheses
// made brackets. Check that this holds for every one node names.
//
const dialect_long = new Intl.DisplayNames("en", { type: "language" })
const standard_long = new Intl.DisplayNames("en", { type: "language", languageDisplay: "standard" })
const standard_short = new Intl.DisplayNames("en", { type: "language", languageDisplay: "standard", style: "short" })
const bracketed = (text) => text.replaceAll("(", "[").replaceAll(")", "]")
for (const { code, long, short } of [...regions, ...scripts]) {
  const tag = `xx-${code}`
  if (Intl.getCanonicalLocales(tag)[0] !== tag) continue
  if (standard_long.of(tag) !== `xx (${bracketed(long)})`) fail(`composite name differs for ${code}: ${standard_long.of(tag)}`)
  if (standard_short.of(tag) !== `xx (${bracketed(short)})`) fail(`composite short name differs for ${code}: ${standard_short.of(tag)}`)
}

//
// Dialects: the language_script, language_region and language_script_region keys CLDR's English
// names, with the names node gives them.
//
const dialect_short = new Intl.DisplayNames("en", { type: "language", style: "short" })
const dialect_keys = new Set()
for (const match of cldr.matchAll(/<language type="([a-z]+_[A-Za-z0-9_]+)"/g)) dialect_keys.add(match[1])
const dialects = []
for (const key of dialect_keys) {
  const tag = key.replaceAll("_", "-")
  if (Intl.getCanonicalLocales(tag)[0] !== tag) continue
  const long = dialect_long.of(tag)
  if (long === standard_long.of(tag)) continue
  dialects.push({ code: key, long, short: dialect_short.of(tag) })
}
// No other language and region or language and script pair has a dialect name.
const dialect_set = new Set(dialects.map((entry) => entry.code))
for (const { code: language } of languages) {
  for (const { code: other } of [...regions, ...scripts]) {
    const tag = `${language}-${other}`
    if (Intl.getCanonicalLocales(tag)[0] !== tag) continue
    if (dialect_long.of(tag) !== standard_long.of(tag) && !dialect_set.has(`${language}_${other}`)) fail(`unlisted dialect ${tag}: ${dialect_long.of(tag)}`)
  }
}

//
// Variants: the ones CLDR's English names, keyed in uppercase, with the name node gives each.
//
const variants = []
for (const match of cldr.matchAll(/<variant type="([0-9A-Za-z]+)"(?: alt="[a-z]+")?>/g)) {
  const code = match[1].toUpperCase()
  if (variants.some((entry) => entry.code === code)) continue
  // Not skipped when it is not canonical: posix becomes a keyword, and is still named.
  const long = standard_long.of(`en-${code.toLowerCase()}`)
  const found = /^English \((.*)\)$/.exec(long)
  if (!found || found[1] === code) continue
  variants.push({ code, long: found[1], short: found[1] })
}

//
// Calendars: the calendar types CLDR's English names, and the two codes V8 renames before it
// asks ICU, with the names node gives them. Every style gives the same name.
//
const calendar_long = names({ type: "calendar" })
const calendar_short = names({ type: "calendar", style: "short" })
const calendars = []
const calendar_codes = new Set(["gregory", "ethioaa"])
for (const match of cldr.matchAll(/<type key="calendar" type="([a-z0-9-]+)"/g)) calendar_codes.add(match[1])
for (const code of calendar_codes) {
  let long
  try {
    long = calendar_long.of(code)
  } catch {
    continue
  }
  if (long === undefined) continue
  if (calendar_short.of(code) !== long) fail(`calendar styles differ for ${code}`)
  calendars.push({ code, long, short: long })
}

let pool = Buffer.alloc(0)
const pieces = new Map()
function piece(value) {
  if (!pieces.has(value)) {
    const bytes = Buffer.from(value, "utf8")
    if (bytes.length > 255) fail(`too long: ${value}`)
    pieces.set(value, { start: pool.length, length: bytes.length })
    pool = Buffer.concat([pool, bytes])
  }
  const { start, length } = pieces.get(value)
  return `.{ .start = ${start}, .length = ${length} }`
}

const lines = []
lines.push("//")
lines.push(`// Display names for Intl.DisplayNames, generated by scripts/gen-intl-display-names.mjs from`)
lines.push(`// node ${process.version} (ICU ${process.versions.icu}, CLDR ${process.versions.cldr}, English). Do not edit by hand.`)
lines.push("//")
lines.push("")
lines.push("//")
lines.push("// A piece of `text`: `length` bytes of UTF-8 from `start`. The tables hold no pointers, so")
lines.push("// they need no relocations in the runtime image.")
lines.push("//")
lines.push("pub const Text = struct { start: u16, length: u8 };")
lines.push("")
lines.push("//")
lines.push("// A code and its long and short names. Each table is sorted by code, byte by byte.")
lines.push("//")
lines.push("pub const Name = struct { code: Text, long: Text, short: Text };")
lines.push("")
function table(name, comment, entries) {
  entries.sort(by_code)
  lines.push("//")
  lines.push(`// ${comment}`)
  lines.push("//")
  lines.push(`pub const ${name} = [_]Name{`)
  for (const entry of entries) lines.push(`    .{ .code = ${piece(entry.code)}, .long = ${piece(entry.long)}, .short = ${piece(entry.short)} },`)
  lines.push("};")
  lines.push("")
}
table("languages", "Languages, by canonical code.", languages)
table("dialects", "Dialects, by language and script or region joined by an underscore.", dialects)
table("regions", "Regions, by code in uppercase or three digits.", regions)
table("scripts", "Scripts, by code in title case.", scripts)
table("variants", "Variants, by code in uppercase.", variants)
table("calendars", "Calendars, by the code passed to of(). Every style gives the long name.", calendars)
const characters = [...pool.toString("utf8")]
if (pool.length > 65535) fail("text pool too long")
const chunks = []
for (let index = 0; index < characters.length; index += 80) chunks.push(quote(characters.slice(index, index + 80).join("")))
lines.push("pub const text =")
lines.push(chunks.map((chunk) => `    ${chunk}`).join(" ++\n") + ";")
lines.push("")
lines.push("//")
lines.push("// The bytes of a piece of text.")
lines.push("//")
lines.push("pub fn text_of(piece: Text) []const u8 {")
lines.push("    return text[piece.start..][0..piece.length];")
lines.push("}")
lines.push("")
writeFileSync(output, lines.join("\n"))
console.log(`Wrote ${languages.length} languages, ${dialects.length} dialects, ${regions.length} regions, ${scripts.length} scripts, ${variants.length} variants and ${calendars.length} calendars to ${output}.`)
