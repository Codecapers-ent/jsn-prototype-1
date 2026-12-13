// Calls optional methods on objects from a plugin list, keeping this and skipping missing parts.
const plugins = [
  {
    name: "spell-check",
    hooks: {
      prefix: "[spell]",
      beforeSave(text) {
        return `${this.prefix} checked ${text.length} characters`
      },
    },
  },
  { name: "word-count", hooks: { afterSave: text => `${text.split(" ").length} words` } },
  { name: "broken", hooks: null },
  { name: "empty" },
]

const document = "the quick brown fox"
for (const plugin of plugins) {
  const before = plugin.hooks?.beforeSave?.(document) ?? "no beforeSave hook"
  const after = plugin.hooks?.afterSave?.(document) ?? "no afterSave hook"
  console.log(`${plugin.name.padEnd(12)} ${before} | ${after}`)
}

const lookup = { users: new Map([["ana", { profile: { tags: ["admin"] } }]]) }
console.log(lookup.users.get("ana")?.profile.tags?.[0])
console.log(lookup.users.get("bob")?.profile.tags[0])
console.log(lookup.groups?.get("staff").size)

const calls = []
const chain = {
  step(label) {
    calls.push(label)
    return label === "stop" ? null : this
  },
}
chain.step("one")?.step("two")?.step("stop")?.step("never")
console.log("steps taken:", calls.join(", "))

const optionalFunction = plugins.length > 10 ? () => 1 : null
console.log("calling a null function optionally:", optionalFunction?.())
console.log("optional call on a member that is not a function throws:", (() => {
  try {
    return { notCallable: 5 }.notCallable?.()
  } catch (error) {
    return error.name
  }
})())
