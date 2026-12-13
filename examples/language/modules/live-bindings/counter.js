// Exports a let binding and functions that change it, so importers see each new value.
export let count = 0
export let lastAction = "none"

export function increment() {
  count++
  lastAction = "increment"
}

export function reset() {
  count = 0
  lastAction = "reset"
}

export var hoistedLater = "var exports are live too"
