// Imports modules that share a dependency and prints the order the module bodies run in.
console.log("main.js body runs last, even though this line comes first")
import { connection } from "./database.js"
import { store } from "./cache.js"
import "./setup.js"

store.set("connection", connection)
console.log(store.get("connection"), "setup ran", globalThis.setupCount, "time")
