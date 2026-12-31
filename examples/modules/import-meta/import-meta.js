//
// Reads import.meta in the entry module and in imported modules. Each module has its own
// import.meta object, with a null prototype and a url property that holds the module's file URL.
// Only the end of each URL is printed, so the output stays the same wherever the files are.
//

import { meta as deepMeta, urlEnd } from "./lib/nested/deep.js"
import { fileName } from "./lib/with space.js"

const url = import.meta.url
console.log(`the url starts with file:/// : ${url.startsWith("file:///")}`)
console.log(`the url ends with the file name: ${url.split("/").at(-1)}`)
console.log(`the nested module's url ends with: ${urlEnd}`)
console.log(`a space in a file name is written as: ${fileName}`)
console.log(`typeof import.meta: ${typeof import.meta}`)
console.log(`its prototype is null: ${Object.getPrototypeOf(import.meta) === null}`)
console.log(`each read gives the same object: ${import.meta === import.meta}`)
console.log(`each module has its own: ${import.meta !== deepMeta}`)
import.meta.custom = "a property added at run time"
console.log(`it can take new properties: ${import.meta.custom}`)
console.log(`url is a string: ${typeof deepMeta.url === "string"}`)
console.log(`its properties: ${Object.keys(deepMeta)}`)
console.log(`main in the entry module and in an import: ${import.meta.main}, ${deepMeta.main}`)
