//
// Assigns its exports with types around them, which hide no name.
//
interface Counts {
  exports: number
}
const counts: Counts = { exports: 5 }
exports.typed = 1 satisfies number
exports.counted = counts.exports as number
module.exports.last = "last" as string
