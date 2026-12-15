// Generates src/runtime/unicode-properties.zig: the code point ranges of every Unicode property
// that ECMA-262 2025 allows in \p{...} (tables 66, 67 and 68), read from the running node's
// RegExp engine. See gen-unicode-properties.md.
import { readFileSync, writeFileSync } from "node:fs"

const output = process.argv[2] ?? "src/runtime/unicode-properties.zig"
// test262's generated tests of the properties of strings, whose matchStrings are the candidates
// (kept only when this node's /^\p{...}$/v matches them).
const stringTests = process.argv[3] ?? "/tmp/test262/test/built-ins/RegExp/property-escapes/generated/strings"
const stringProperties = ["Basic_Emoji", "Emoji_Keycap_Sequence", "RGI_Emoji_Modifier_Sequence",
  "RGI_Emoji_Flag_Sequence", "RGI_Emoji_Tag_Sequence", "RGI_Emoji_ZWJ_Sequence", "RGI_Emoji"]

// Table 67: binary properties (long names and aliases).
const binary = [
  ["ASCII"], ["ASCII_Hex_Digit", "AHex"], ["Alphabetic", "Alpha"], ["Any"], ["Assigned"],
  ["Bidi_Control", "Bidi_C"], ["Bidi_Mirrored", "Bidi_M"], ["Case_Ignorable", "CI"], ["Cased"],
  ["Changes_When_Casefolded", "CWCF"], ["Changes_When_Casemapped", "CWCM"],
  ["Changes_When_Lowercased", "CWL"], ["Changes_When_NFKC_Casefolded", "CWKCF"],
  ["Changes_When_Titlecased", "CWT"], ["Changes_When_Uppercased", "CWU"], ["Dash"],
  ["Default_Ignorable_Code_Point", "DI"], ["Deprecated", "Dep"], ["Diacritic", "Dia"], ["Emoji"],
  ["Emoji_Component", "EComp"], ["Emoji_Modifier", "EMod"], ["Emoji_Modifier_Base", "EBase"],
  ["Emoji_Presentation", "EPres"], ["Extended_Pictographic", "ExtPict"], ["Extender", "Ext"],
  ["Grapheme_Base", "Gr_Base"], ["Grapheme_Extend", "Gr_Ext"], ["Hex_Digit", "Hex"],
  ["IDS_Binary_Operator", "IDSB"], ["IDS_Trinary_Operator", "IDST"], ["ID_Continue", "IDC"],
  ["ID_Start", "IDS"], ["Ideographic", "Ideo"], ["Join_Control", "Join_C"],
  ["Logical_Order_Exception", "LOE"], ["Lowercase", "Lower"], ["Math"],
  ["Noncharacter_Code_Point", "NChar"], ["Pattern_Syntax", "Pat_Syn"],
  ["Pattern_White_Space", "Pat_WS"], ["Quotation_Mark", "QMark"], ["Radical"],
  ["Regional_Indicator", "RI"], ["Sentence_Terminal", "STerm"], ["Soft_Dotted", "SD"],
  ["Terminal_Punctuation", "Term"], ["Unified_Ideograph", "UIdeo"], ["Uppercase", "Upper"],
  ["Variation_Selector", "VS"], ["White_Space", "space"], ["XID_Continue", "XIDC"],
  ["XID_Start", "XIDS"],
]

// Table 68: General_Category values (long name, aliases).
const categories = [
  ["Cased_Letter", "LC"], ["Close_Punctuation", "Pe"], ["Connector_Punctuation", "Pc"],
  ["Control", "Cc", "cntrl"], ["Currency_Symbol", "Sc"], ["Dash_Punctuation", "Pd"],
  ["Decimal_Number", "Nd", "digit"], ["Enclosing_Mark", "Me"], ["Final_Punctuation", "Pf"],
  ["Format", "Cf"], ["Initial_Punctuation", "Pi"], ["Letter", "L"], ["Letter_Number", "Nl"],
  ["Line_Separator", "Zl"], ["Lowercase_Letter", "Ll"], ["Mark", "M", "Combining_Mark"],
  ["Math_Symbol", "Sm"], ["Modifier_Letter", "Lm"], ["Modifier_Symbol", "Sk"],
  ["Nonspacing_Mark", "Mn"], ["Number", "N"], ["Open_Punctuation", "Ps"], ["Other", "C"],
  ["Other_Letter", "Lo"], ["Other_Number", "No"], ["Other_Punctuation", "Po"],
  ["Other_Symbol", "So"], ["Paragraph_Separator", "Zp"], ["Private_Use", "Co"],
  ["Punctuation", "P", "punct"], ["Separator", "Z"], ["Space_Separator", "Zs"],
  ["Spacing_Mark", "Mc"], ["Surrogate", "Cs"], ["Symbol", "S"], ["Titlecase_Letter", "Lt"],
  ["Unassigned", "Cn"], ["Uppercase_Letter", "Lu"],
]

// All code points but the surrogates as one string, with the code point at each index; the
// surrogates (which would pair up) are tested one by one.
const codes = []
let text = ""
const parts = []
for (let c = 0; c <= 0x10ffff; c++) {
  if (c >= 0xd800 && c <= 0xdfff) continue
  const s = String.fromCodePoint(c)
  for (let i = 0; i < s.length; i++) codes.push(c)
  parts.push(s)
}
text = parts.join("")
function rangesOf(source) {
  const single = new RegExp(source, "u")
  const hits = []
  for (const match of text.matchAll(new RegExp(source + "+", "gu"))) {
    hits.push([codes[match.index], codes[match.index + match[0].length - 1]])
  }
  for (let c = 0xd800; c <= 0xdfff; c++) if (single.test(String.fromCharCode(c))) hits.push([c, c])
  hits.sort((a, b) => a[0] - b[0])
  const ranges = []
  for (const [l, h] of hits) {
    const last = ranges[ranges.length - 1]
    if (last && last[1] + 1 >= l) last[1] = Math.max(last[1], h)
    else ranges.push([l, h])
  }
  return ranges
}

function valid(source) {
  try {
    new RegExp(source, "u")
    return true
  } catch {
    return false
  }
}

// Scripts: the long names node knows, with their aliases found by trying every 4-letter code
// (and the few others) against the long name's ranges.
const candidates = new Set()
const letters = "abcdefghijklmnopqrstuvwxyz"
for (const a of letters.toUpperCase())
  for (const b of letters)
    for (const c of letters)
      for (const d of letters) {
        const code = a + b + c + d
        if (valid(`\\p{sc=${code}}`)) candidates.add(code)
      }
const longScripts = `Adlam Ahom Anatolian_Hieroglyphs Arabic Armenian Avestan Balinese Bamum Bassa_Vah Batak Bengali
Bhaiksuki Bopomofo Brahmi Braille Buginese Buhid Canadian_Aboriginal Carian Caucasian_Albanian Chakma Cham
Cherokee Chorasmian Common Coptic Cuneiform Cypriot Cypro_Minoan Cyrillic Deseret Devanagari Dives_Akuru
Beria_Erfe Dogra Duployan Egyptian_Hieroglyphs Elbasan Elymaic Ethiopic Garay Georgian Glagolitic Gothic Grantha Greek
Gujarati Gunjala_Gondi Gurmukhi Gurung_Khema Han Hangul Hanifi_Rohingya Hanunoo Hatran Hebrew Hiragana
Imperial_Aramaic Inherited Inscriptional_Pahlavi Inscriptional_Parthian Javanese Kaithi Kannada Katakana
Kawi Kayah_Li Kharoshthi Khitan_Small_Script Khmer Khojki Khudawadi Kirat_Rai Lao Latin Lepcha Limbu Linear_A
Linear_B Lisu Lycian Lydian Mahajani Makasar Malayalam Mandaic Manichaean Marchen Masaram_Gondi Medefaidrin
Meetei_Mayek Mende_Kikakui Meroitic_Cursive Meroitic_Hieroglyphs Miao Modi Mongolian Mro Multani Myanmar
Nabataean Nag_Mundari Nandinagari New_Tai_Lue Newa Nko Nushu Nyiakeng_Puachue_Hmong Ogham Ol_Chiki Ol_Onal
Old_Hungarian Old_Italic Old_North_Arabian Old_Permic Old_Persian Old_Sogdian Old_South_Arabian Old_Turkic
Old_Uyghur Oriya Osage Osmanya Pahawh_Hmong Palmyrene Pau_Cin_Hau Phags_Pa Phoenician Psalter_Pahlavi Rejang
Runic Samaritan Saurashtra Sharada Shavian Siddham Sidetic SignWriting Sinhala Sogdian Sora_Sompeng Soyombo Sundanese
Sunuwar Syloti_Nagri Syriac Tagalog Tagbanwa Tai_Le Tai_Tham Tai_Viet Tai_Yo Takri Tamil Tangsa Tangut Telugu Thaana
Thai Tibetan Tifinagh Tirhuta Todhri Tolong_Siki Toto Tulu_Tigalari Ugaritic Vai Vithkuqi Wancho Warang_Citi Yezidi Yi
Zanabazar_Square Unknown Qaac Qaai`.split(/\s+/).filter((name) => valid(`\\p{sc=${name}}`))

const tables = [] // { key, ranges }
const names = [] // [name, key]
let key = 0
function add(aliases, source) {
  const ranges = rangesOf(source)
  tables.push(ranges)
  for (const alias of aliases) names.push([alias, key])
  key++
}

const lines = []
for (const aliases of binary) add(aliases, `\\p{${aliases[0]}}`)
const binaryNames = names.splice(0)
for (const aliases of categories) add(aliases, `\\p{gc=${aliases[0]}}`)
const gcNames = names.splice(0)

// Group the script codes by their ranges; node accepts the long name for each code via its
// canonical form, so the long names come from the SCRIPTS list in the .md (env SCRIPTS).
const scNames = []
const scxNames = []
const byRanges = new Map()
for (const code of [...candidates].sort()) {
  const sc = rangesOf(`\\p{sc=${code}}`)
  const id = JSON.stringify(sc)
  if (!byRanges.has(id)) byRanges.set(id, { codes: [], sc, scx: rangesOf(`\\p{scx=${code}}`) })
  byRanges.get(id).codes.push(code)
}
for (const name of longScripts) {
  const sc = rangesOf(`\\p{sc=${name}}`)
  const entry = byRanges.get(JSON.stringify(sc))
  if (entry) entry.codes.push(name)
}
for (const entry of byRanges.values()) {
  tables.push(entry.sc)
  for (const code of entry.codes) scNames.push([code, key])
  key++
  tables.push(entry.scx)
  for (const code of entry.codes) scxNames.push([code, key])
  key++
}

// Reads a JS string literal with \\xHH, \\uHHHH and \\u{H...} escapes.
function unescape(literal) {
  return literal.slice(1, -1).replace(/\\(?:x([0-9A-Fa-f]{2})|u\{([0-9A-Fa-f]+)\}|u([0-9A-Fa-f]{4})|(.))/g,
    (_, x, braced, u, other) => other ?? String.fromCodePoint(parseInt(x ?? braced ?? u, 16)))
}

// Properties of strings: code points go to a range table, longer strings to a list.
const stringEntries = []
for (const name of stringProperties) {
  const source = readFileSync(`${stringTests}/${name}.js`, "utf8")
  const list = source.slice(source.indexOf("matchStrings: ["), source.indexOf("],", source.indexOf("matchStrings: [")))
  const candidates = (list.match(/"(?:[^"\\]|\\.)*"/g) ?? []).map(unescape)
  const exact = new RegExp(`^\\p{${name}}$`, "v")
  const kept = candidates.filter((text) => exact.test(text))
  const points = [...new Set(kept.filter((text) => [...text].length === 1).map((text) => text.codePointAt(0)))].sort((a, b) => a - b)
  const ranges = []
  for (const c of points) {
    const last = ranges[ranges.length - 1]
    if (last && last[1] + 1 === c) last[1] = c
    else ranges.push([c, c])
  }
  tables.push(ranges)
  const strings = kept.filter((text) => [...text].length > 1).map((text) => [...text].map((ch) => ch.codePointAt(0)))
  stringEntries.push({ name, table: key, strings })
  key++
}

const zig = []
zig.push("//")
zig.push("// Generated by scripts/gen-unicode-properties.mjs from node " + process.version + " (Unicode " + process.versions.unicode + "). Do not edit.")
zig.push("// The code point ranges of the Unicode properties of ECMA-262 2025 tables 66 to 68.")
zig.push("//")
zig.push("")
zig.push("pub const Range = struct { low: u21, high: u21 };")
zig.push("pub const Entry = struct { name: []const u8, table: u16 };")
zig.push("")
zig.push("pub const tables = [_][]const Range{")
for (const ranges of tables) {
  zig.push("    &.{" + ranges.map(([l, h]) => `.{.low=${l},.high=${h}}`).join(",") + "},")
}
zig.push("};")
function emit(label, list) {
  list.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
  zig.push(`pub const ${label} = [_]Entry{`)
  for (const [name, k] of list) zig.push(`    .{ .name = "${name}", .table = ${k} },`)
  zig.push("};")
}
emit("binary_properties", binaryNames)
emit("general_categories", gcNames)
emit("scripts", scNames)
emit("script_extensions", scxNames)
zig.push("pub const StringProperty = struct { name: []const u8, table: u16, strings: []const []const u21 };")
zig.push("pub const string_properties = [_]StringProperty{")
for (const entry of stringEntries) {
  zig.push(`    .{ .name = "${entry.name}", .table = ${entry.table}, .strings = &.{`)
  for (const string of entry.strings) zig.push("        &.{" + string.join(",") + "},")
  zig.push("    } },")
}
zig.push("};")
writeFileSync(output, zig.join("\n") + "\n")
