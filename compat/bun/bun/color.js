// Behaviour: Bun.color, between colour formats
//
// Reads colours in several forms and writes each output format.
//

const formats = ["css", "hex", "HEX", "rgb", "rgba", "number", "[rgb]", "{rgba}"]
for (const input of ["red", "#0f08", "rgb(1, 2, 3)", "hsl(120, 50%, 50%)", 0xff00ff, [10, 20, 30]]) {
  console.log(JSON.stringify(formats.map(format => Bun.color(input, format))))
}
console.log(Bun.color("not a colour", "css"), JSON.stringify(Bun.color("red", "ansi-16m")))
