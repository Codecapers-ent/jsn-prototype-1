// Behaviour: Bun.Terminal, a child in a pseudo-terminal
//
// Runs a command that asks whether it has a terminal, and how large it is.
//

let output = ""
const child = Bun.spawn(["sh", "-c", "test -t 1 && echo terminal; stty size"], {
  terminal: {
    cols: 50, rows: 20, data: (terminal, data) => { output += new TextDecoder().decode(data) },
  },
})
await child.exited
while (!output.includes("50")) {
  await Bun.sleep(5)
}
console.log(JSON.stringify(output))
child.terminal.close()
console.log(child.terminal.closed)
