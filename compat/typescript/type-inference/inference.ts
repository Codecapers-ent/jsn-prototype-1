// Best common type and contextual typing
//
// Type Inference: code with no annotations at all is TypeScript too, and runs as is.

const mixed = [0, 1, null, "two"]
const lengths = ["a", "bb"].map(text => text.length)
const onEvent: (event: { button: number }) => number = event => event.button
console.log(mixed.length, lengths.join(","), onEvent({ button: 2 }))
