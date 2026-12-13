// Picks fallback values with ?? and compares it with ||, which also replaces 0 and "".
const settings = { volume: 0, nickname: "", retries: null, theme: undefined, debug: false }

console.log("volume:", settings.volume ?? 50, "vs", settings.volume || 50)
console.log("nickname:", JSON.stringify(settings.nickname ?? "anon"), "vs", settings.nickname || "anon")
console.log("retries:", settings.retries ?? 3, "vs", settings.retries || 3)
console.log("theme:", settings.theme ?? "light")
console.log("debug:", settings.debug ?? true, "vs", settings.debug || true)
console.log("NaN is kept:", NaN ?? 1)

const first = null
const second = undefined
const third = "third"
console.log("chained:", first ?? second ?? third)

let evaluated = false
const value = "present" ?? (evaluated = true)
console.log(value, "right side evaluated:", evaluated)

console.log("needs parentheses with ||:", (null || undefined) ?? "fallback")

function port(config) {
  return config?.server?.port ?? 8080
}
console.log(port({ server: { port: 0 } }), port({ server: {} }), port(null))
