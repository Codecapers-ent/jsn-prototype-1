import { greet } from "../greetings.js"

export function farewell() {
  console.log("Goodbye from parting/farewells.js")
}

export function signOff() {
  greet()
  console.log("Signing off")
}
