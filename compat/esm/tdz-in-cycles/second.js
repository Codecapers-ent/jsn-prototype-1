import { read } from "./first.js"

try {
  read()
} catch (error) {
  console.log(error.constructor.name)
}
export let value = "ready"
console.log(read())
