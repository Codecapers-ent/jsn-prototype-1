//
// Writes src/runtime/unicode-segmentation-table.zig, the Unicode properties that text
// segmentation (Intl.Segmenter) uses: Grapheme_Cluster_Break, Indic_Conjunct_Break,
// Extended_Pictographic, Word_Break, Sentence_Break, and the Han, Hiragana, Ideographic and
// Line_Break=Complex_Context sets ICU's word rules name. It reads ICU's ppucd.txt, the
// preparsed Unicode Character Database, and checks what node's RegExp can check against node.
// See gen-unicode-segmentation.md.
//

import { readFileSync, writeFileSync } from "node:fs"

const ppucd_path = process.argv[2]
const output = process.argv[3] ?? "src/runtime/unicode-segmentation-table.zig"
if (!ppucd_path) {
  console.error("usage: node scripts/gen-unicode-segmentation.mjs <ppucd.txt> [output]")
  process.exit(2)
}

function fail(message) {
  console.error(message)
  process.exit(1)
}

//
// ppucd.txt: a "defaults" line, "block" lines and "cp" and "unassigned" lines. A code point in a
// block has the properties of the defaults, then of its block, then of its own "cp" line if it
// has one. A code point on an "unassigned" line, or in no block, has the defaults' and its own
// line's.
//
function parse_properties(fields) {
  const properties = new Map()
  for (const field of fields) {
    if (!field) continue
    const equals = field.indexOf("=")
    if (equals >= 0) properties.set(field.slice(0, equals), field.slice(equals + 1))
    else if (field[0] === "-") properties.set(field.slice(1), false)
    else properties.set(field, true)
  }
  return properties
}

function parse_range(text) {
  const [low, high] = text.split("..")
  return [parseInt(low, 16), parseInt(high ?? low, 16)]
}

const lines = readFileSync(ppucd_path, "utf8").split("\n")
const unicode_version = lines.find((line) => line.startsWith("ucd;"))?.split(";")[1]
if (!unicode_version) fail("ppucd.txt has no ucd line")
if (!process.versions.unicode.startsWith(unicode_version.split(".").slice(0, 2).join("."))) {
  fail(`ppucd.txt is Unicode ${unicode_version}, node has ${process.versions.unicode}`)
}
let defaults = new Map()
const block_of = new Array(0x110000).fill(null)
const own_of = new Array(0x110000).fill(null)
const assigned = new Uint8Array(0x110000)
for (const line of lines) {
  const fields = line.split(";")
  if (fields[0] === "defaults") {
    defaults = parse_properties(fields.slice(2))
  } else if (fields[0] === "block") {
    const [low, high] = parse_range(fields[1])
    const properties = parse_properties(fields.slice(2))
    for (let code = low; code <= high; code++) {
      block_of[code] = properties
      assigned[code] = 1
    }
  } else if (fields[0] === "cp" || fields[0] === "unassigned") {
    const [low, high] = parse_range(fields[1])
    const properties = parse_properties(fields.slice(2))
    for (let code = low; code <= high; code++) {
      own_of[code] = properties
      assigned[code] = fields[0] === "cp" ? 1 : 0
    }
  }
}

function property(code, name) {
  const own = own_of[code]
  if (own && own.has(name)) return own.get(name)
  const block = block_of[code]
  if (assigned[code] && block && block.has(name)) return block.get(name)
  return defaults.get(name)
}

const grapheme_values = ["XX", "CR", "LF", "CN", "EX", "ZWJ", "RI", "PP", "SM", "L", "V", "T", "LV", "LVT"]
const conjunct_values = ["None", "Consonant", "Extend", "Linker"]
const word_values = ["XX", "CR", "LF", "NL", "Extend", "ZWJ", "RI", "FO", "KA", "HL", "LE", "SQ", "DQ", "MB", "ML", "MN", "NU", "EX", "WSegSpace"]
const sentence_values = ["XX", "CR", "LF", "EX", "SE", "FO", "SP", "LO", "UP", "LE", "NU", "AT", "SC", "ST", "CL"]

function index_in(values, value, name, code) {
  const index = values.indexOf(value)
  if (index < 0) fail(`U+${code.toString(16)} has ${name}=${value}, which the table has no number for`)
  return index
}

//
// The packed value of a code point: Grapheme_Cluster_Break in bits 0-3, Indic_Conjunct_Break
// in 4-5, Extended_Pictographic in 6, Word_Break in 7-11, Sentence_Break in 12-15, then Han,
// Hiragana, Ideographic and Complex_Context in bits 16 to 19.
//
const values = new Uint32Array(0x110000)
for (let code = 0; code < 0x110000; code++) {
  const text = String.fromCodePoint(code)
  const extended_pictographic = property(code, "ExtPict") === true
  const ideographic = property(code, "Ideo") === true
  const script = property(code, "sc")
  if (extended_pictographic !== /^\p{Extended_Pictographic}$/u.test(text)) fail(`U+${code.toString(16)}: Extended_Pictographic differs from node's`)
  if (ideographic !== /^\p{Ideographic}$/u.test(text)) fail(`U+${code.toString(16)}: Ideographic differs from node's`)
  if ((script === "Hani") !== /^\p{sc=Han}$/u.test(text)) fail(`U+${code.toString(16)}: Script Han differs from node's`)
  if ((script === "Hira") !== /^\p{sc=Hiragana}$/u.test(text)) fail(`U+${code.toString(16)}: Script Hiragana differs from node's`)
  if (!new RegExp(`^\\p{gc=${property(code, "gc")}}$`, "u").test(text)) fail(`U+${code.toString(16)}: General_Category differs from node's`)
  values[code] =
    index_in(grapheme_values, property(code, "GCB"), "GCB", code) |
    (index_in(conjunct_values, property(code, "InCB"), "InCB", code) << 4) |
    ((extended_pictographic ? 1 : 0) << 6) |
    (index_in(word_values, property(code, "WB"), "WB", code) << 7) |
    (index_in(sentence_values, property(code, "SB"), "SB", code) << 12) |
    ((script === "Hani" ? 1 : 0) << 16) |
    ((script === "Hira" ? 1 : 0) << 17) |
    ((ideographic ? 1 : 0) << 18) |
    ((property(code, "lb") === "SA" ? 1 : 0) << 19)
}

const starts = []
const runs = []
for (let code = 0; code < 0x110000; code++) {
  if (code === 0 || values[code] !== values[code - 1]) {
    starts.push(code)
    runs.push(values[code])
  }
}

function rows(items, per_line) {
  const out = []
  for (let index = 0; index < items.length; index += per_line) out.push("    " + items.slice(index, index + per_line).join(", ") + ",")
  return out.join("\n")
}

const text = `//
// Generated by scripts/gen-unicode-segmentation.mjs from ICU's ppucd.txt (Unicode ${unicode_version}). Do not edit.
// The segmentation properties of every code point, as runs: run i starts at starts[i] and every
// code point up to the next start has values[i]. unicode-segmentation.zig unpacks a value.
//

pub const unicode_version = "${unicode_version}";

pub const starts = [_]u21{
${rows(starts.map(String), 16)}
};

pub const values = [_]u32{
${rows(runs.map(String), 16)}
};
`
writeFileSync(output, text)
console.log(`wrote ${output}: ${starts.length} runs`)
