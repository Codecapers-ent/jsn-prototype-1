export const answer = 42
export function greet(name) {
  return `hello ${name}`
}
export class Point {
  constructor(x, y) {
    this.x = x
    this.y = y
  }
  sum() {
    return this.x + this.y
  }
}
const inside = "exported under another name"
export { inside as renamedInside }
