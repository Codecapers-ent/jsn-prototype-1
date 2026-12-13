//
// Parses and runs the text commands of a todo session, such as `add "Buy milk" high 2026-01-04`
// or `tag 2 home`, against a task list.
//

//
// Splits the command into words, keeping text in double quotes as one word.
//
export function splitWords(command) {
  const words = []
  for (const match of command.matchAll(/"([^"]*)"|(\S+)/g)) {
    words.push(match[1] ?? match[2])
  }
  return words
}

//
// Parses the text as a task id. Throws a TypeError when it is not a whole number.
//
function parseId(text) {
  if (!/^\d+$/.test(text ?? "")) {
    throw new TypeError(`"${text}" is not a task id`)
  }
  return Number.parseInt(text, 10)
}

//
// Runs one command on the list and returns the line to print about it.
//
export function runCommand(list, command) {
  const [name, ...args] = splitWords(command)
  switch (name) {
    case "add": {
      const [title, priority, due] = args
      const task = list.add(title, {
        priority,
        due,
      })
      return `task ${task.id}: ${task.title}`
    }
    case "done":
      list.setDone(parseId(args[0]), true)
      return `done: ${list.get(parseId(args[0])).title}`
    case "reopen":
      list.setDone(parseId(args[0]), false)
      return `reopened: ${list.get(parseId(args[0])).title}`
    case "tag":
      for (const tag of args.slice(1)) {
        list.tag(parseId(args[0]), tag)
      }
      return `tags of ${args[0]}: ${list.get(parseId(args[0])).tags.join(", ")}`
    case "untag":
      list.untag(parseId(args[0]), args[1])
      return `tags of ${args[0]}: ${list.get(parseId(args[0])).tags.join(", ") || "none"}`
    case "rename": {
      const task = list.get(parseId(args[0]))
      task.title = args[1]
      return `renamed ${args[0]} to ${task.title}`
    }
    case "remove":
      list.remove(parseId(args[0]))
      return `removed ${args[0]}, ${list.size} left`
    case "undo":
      return `undo: ${list.undo() ?? "nothing to undo"}`
    default:
      throw new SyntaxError(`unknown command "${name}"`)
  }
}
