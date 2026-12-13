// `export { a as default }` is a default export too, so a second one is an error.
const a = 1
export { a as default }
export default 2
