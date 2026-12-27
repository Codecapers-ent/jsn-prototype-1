// Behaviour: Bun.plugin, a virtual module from an object
//
// Registers a module that a later import() finds.
//

Bun.plugin({
  name: "virtual",
  setup(builder) {
    builder.module("virtual:answer", () => ({ exports: { answer: 42 }, loader: "object" }))
  },
})
const name = "virtual:answer"
console.log((await import(name)).answer)
Bun.plugin.clearAll()
