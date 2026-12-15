// Intersection types and generic object types
//
// Object Types: `A & B` and `Box<T>` are erased.

interface Colorful { color: string }
interface Circle { radius: number }
type ColorfulCircle = Colorful & Circle
interface Box<Type> { contents: Type }

const circle: ColorfulCircle = { color: "red", radius: 4 }
const box: Box<string[]> = { contents: ["x", "y"] }
console.log(circle.color, circle.radius, box.contents.length)
