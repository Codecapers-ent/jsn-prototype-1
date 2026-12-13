// Imports a module whose body throws, so main.js never runs and the program exits with code 1.
import { log } from "./logger.js"
import { value } from "./failing.js"

log(`main.js runs with ${value}`)
