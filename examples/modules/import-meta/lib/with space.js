//
// Has a space in its file name, so its import.meta.url shows how a URL writes the space.
//

//
// The file name part of this module's URL.
//
export const fileName = import.meta.url.split("/").at(-1)
