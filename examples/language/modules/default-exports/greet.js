// Exports a named binding as the default export with export { name as default }.
function greet(name) {
  return `Greetings, ${name}`
}
export { greet as default }
