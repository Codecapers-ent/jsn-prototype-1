//
// Formats tasks as rows of a fixed-width table for the session's printouts.
//

//
// Returns one row for the task: a check box, the id, the priority, the due day and the title
// with its tags.
//
export function formatTask(task) {
  let box = "[ ]"
  if (task.done) {
    box = "[x]"
  }
  const due = task.due ?? "-"
  let tags = ""
  if (task.tags.length > 0) {
    tags = ` #${task.tags.join(" #")}`
  }
  const id = String(task.id).padStart(2)
  return `${box} ${id}  ${task.priority.padEnd(6)}  ${due.padEnd(10)}  ${task.title}${tags}`
}

//
// Prints the heading and one row for each task, or a note when there is no task.
//
export function printTasks(heading, tasks) {
  console.log(`== ${heading}`)
  let count = 0
  for (const task of tasks) {
    console.log(formatTask(task))
    count += 1
  }
  if (count === 0) {
    console.log("(no tasks)")
  }
}
