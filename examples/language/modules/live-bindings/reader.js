// Reads the counter through its own import, to show every importer shares the same binding.
import { count } from "./counter.js"

export function readCount() {
  return count
}
