import { two } from "./two.js"

export function one() {
  console.log("one before two")
  two()
  console.log("one after two")
  helper()
}

function helper() {
  console.log("one's helper")
}
