//
// Imports itself by its plain path, which is another module when this one was imported with a query.
//
import * as plain from "./names-itself.js"
console.log(`names-itself.js runs as ${import.meta.url.split("/").at(-1)}`)
export const plainUrl = () => plain.url.split("/").at(-1)
export const url = import.meta.url
