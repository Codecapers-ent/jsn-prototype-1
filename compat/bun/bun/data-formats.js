// Behaviour: Bun.TOML, YAML, JSON5, JSONC, JSONL and XML
//
// Parses each format, writes those Bun writes, and prints the name of a syntax error.
//

const show = value => console.log(JSON.stringify(value))
show(Bun.TOML.parse("a = 1\n[b]\nc = [\"x\", 2]\nd = 1.5\n"))
show(Bun.YAML.parse("a: 1\nb:\n  - x\n  - {c: true}\nd: |\n  line\n  two\ne: ~\n"))
show(Bun.YAML.stringify({ a: 1, b: ["x", { c: null }] }, null, 2))
show(Bun.JSON5.parse("{a: 'x', b: [1, .5, 0x10,], /* c */ c: 2}"))
show(Bun.JSON5.stringify({ "a-b": 1, c: "d" }))
show(Bun.JSONC.parse("{\"a\": 1, // comment\n \"b\": [2,],}"))
show(Bun.JSONL.parse("{\"a\":1}\n{\"b\":2}\n"))
show(Bun.XML.parse("<a b=\"1\"><c>text</c><c/></a>"))
for (const [name, text] of [["TOML", "a = "], ["YAML", "a: [1"], ["JSON5", "{a"], ["JSONC", "{"],
  ["XML", "<a>"]]) {
  try {
    console.log(name, Bun[name].parse(text))
  } catch (error) {
    console.log(name, error.name)
  }
}
