// Imports default exports under local names, alone and together with named exports.
import Logger, { timestamp } from "./logger.js"
import double from "./double.js"
import settings from "./settings.js"
import { default as greet } from "./greet.js"
import anonymous from "./anonymous-function.js"

const logger = new Logger("[main]")
logger.log(timestamp(1))
logger.log(`double of 21 is ${double(21)}`)
logger.log(`theme ${settings.theme}, language ${settings.language}`)
logger.log(greet("traveller"))
logger.log(`${anonymous()} named ${anonymous.name}`)
console.log(Logger.name, double.name)
