export function two() {
  console.log("two before three")
  three()
  console.log("two after three")
}

import { three } from "./three.js"
