import { beta } from "./b.js"

export function alpha() {
  console.log("alpha in a.js calls beta in b.js")
  beta()
  console.log("alpha is back")
}

export function gamma() {
  console.log("gamma in a.js")
}
