import { gamma } from "./a.js"

export function beta() {
  console.log("beta in b.js calls gamma in a.js")
  gamma()
  console.log("beta is back")
}
