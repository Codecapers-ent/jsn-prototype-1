// The keyof type operator
//
// Keyof Type Operator: `keyof` types are erased, and the keys are read at run time as usual.

type Point = { x: number; y: number }
type PointKey = keyof Point

const keys: PointKey[] = ["x", "y"]
const point: Point = { x: 1, y: 2 }
console.log(keys.map(key => point[key]).join(","))
