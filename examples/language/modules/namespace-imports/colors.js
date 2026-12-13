// Exports a few colour values and a function that the main module reads through a namespace.
export const red = "#ff0000"
export const green = "#00ff00"
export const blue = "#0000ff"
export function mix(first, second) {
  return `mix(${first}, ${second})`
}
export default "white"
