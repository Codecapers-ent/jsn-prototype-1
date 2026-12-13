//
// Runs a scripted todo session: adds, tags, finishes, renames, removes and undoes tasks through
// text commands, then prints the list in sorted order, the tasks of a tag, the tag counts and the
// list as JSON.
//

import { TaskList } from "./lib/task-list.js"
import { runCommand } from "./lib/commands.js"
import { printTasks } from "./lib/report.js"

//
// The commands of the session, in order. Some of them fail on purpose.
//
const commands = [
  'add "Write the report" high 2026-01-09',
  'add "Buy milk" low',
  'add "Book the dentist" medium 2026-01-04',
  'add "Fix the bike" medium',
  'add "Call the bank" high 2026-01-02',
  "tag 1 work urgent",
  "tag 2 home",
  "tag 4 home weekend",
  "tag 5 urgent",
  "done 5",
  "done 2",
  'rename 4 "  Fix the bike brakes  "',
  'rename 3 "   "',
  "untag 4 weekend",
  "undo",
  "remove 2",
  "undo",
  "reopen 2",
  "undo",
  "done 9",
  'add "Water the plants" urgent',
  "explode 1",
]

const list = new TaskList()
const changes = []
list.onChange((description) => {
  changes.push(description)
})

for (const command of commands) {
  try {
    console.log(`$ ${command}`)
    console.log(`  ${runCommand(list, command)}`)
  } catch (error) {
    console.log(`  ${error.name}: ${error.message}`)
  }
}

printTasks("all tasks", list)
printTasks("open tasks", list.filter((task) => !task.done))
printTasks("tagged home", list.withTag("home"))
printTasks("tagged nothing", list.withTag("nothing"))
console.log(`tag counts: ${list.tagCounts().map(([tag, count]) => `${tag}=${count}`).join(" ")}`)
console.log(`${changes.length} changes, the last: ${changes.at(-1)}`)
console.log(JSON.stringify([...list].slice(0, 2), null, 2))
