//
// Reports its own import.meta from a nested folder, so the importer can compare it with its own.
//

//
// The import.meta object of this module.
//
export const meta = import.meta

//
// The last three parts of this module's URL, which stay the same wherever the examples are.
//
export const urlEnd = import.meta.url.split("/").slice(-3).join("/")
