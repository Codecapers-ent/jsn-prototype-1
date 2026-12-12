export function first() {
  console.log("First")
}

import { shout } from "./shout.js"

export function second() {
  console.log("Second")
  shout()
}

export function third() {
  console.log("Third")
}
