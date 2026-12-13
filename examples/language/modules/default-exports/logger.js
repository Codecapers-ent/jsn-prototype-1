// Exports a class as the default export, beside a named helper.
export default class Logger {
  constructor(prefix) {
    this.prefix = prefix
  }
  log(message) {
    console.log(`${this.prefix} ${message}`)
  }
}

export function timestamp(step) {
  return `step ${step}`
}
