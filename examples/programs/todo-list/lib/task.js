//
// Defines a task of the todo list: a title, a priority, a due day, tags and whether it is done.
// The fields are private, so every change goes through methods that check it.
//

//
// The priorities in order from most to least urgent, so tasks sort by their index here.
//
export const priorities = ["high", "medium", "low"]

//
// One task of the todo list.
//
export class Task {
  //
  // The number that names the task in commands, given by the list.
  //
  #id

  //
  // What the task is.
  //
  #title

  //
  // One of the priorities.
  //
  #priority

  //
  // The day the task is due as YYYY-MM-DD, or undefined when it has no due day. Text in this form
  // sorts in date order.
  //
  #due

  //
  // The tags of the task, in the order they were added.
  //
  #tags = new Set()

  //
  // True once the task is done.
  //
  #done = false

  //
  // Creates the task. Throws a RangeError for a priority that is not one of the priorities.
  //
  constructor(id, title, { priority = "medium", due } = {}) {
    if (!priorities.includes(priority)) {
      throw new RangeError(`unknown priority "${priority}"`)
    }
    this.#id = id
    this.#title = title
    this.#priority = priority
    this.#due = due
  }

  //
  // The number that names the task.
  //
  get id() {
    return this.#id
  }

  //
  // What the task is.
  //
  get title() {
    return this.#title
  }

  //
  // Renames the task. Throws a TypeError for an empty title.
  //
  set title(value) {
    if (value.trim() === "") {
      throw new TypeError("a title cannot be empty")
    }
    this.#title = value.trim()
  }

  //
  // The priority of the task.
  //
  get priority() {
    return this.#priority
  }

  //
  // The due day, or undefined.
  //
  get due() {
    return this.#due
  }

  //
  // Whether the task is done.
  //
  get done() {
    return this.#done
  }

  //
  // The tags in the order they were added.
  //
  get tags() {
    return [...this.#tags]
  }

  //
  // Marks the task done or not done and returns whether that changed anything.
  //
  setDone(value) {
    const changed = this.#done !== value
    this.#done = value
    return changed
  }

  //
  // Adds the tag and returns whether the task did not have it already.
  //
  addTag(tag) {
    const isNew = !this.#tags.has(tag)
    this.#tags.add(tag)
    return isNew
  }

  //
  // Removes the tag and returns whether the task had it.
  //
  removeTag(tag) {
    return this.#tags.delete(tag)
  }

  //
  // Compares two tasks for sorting: open before done, then by priority, then tasks with a due day
  // by that day before tasks without one, then by id.
  //
  static compare(left, right) {
    if (left.done !== right.done) {
      return Number(left.done) - Number(right.done)
    }
    const byPriority = priorities.indexOf(left.priority) - priorities.indexOf(right.priority)
    if (byPriority !== 0) {
      return byPriority
    }
    const leftDue = left.due ?? "9999-99-99"
    const rightDue = right.due ?? "9999-99-99"
    if (leftDue < rightDue) {
      return -1
    }
    if (leftDue > rightDue) {
      return 1
    }
    return left.id - right.id
  }

  //
  // Returns the fields JSON.stringify writes for the task.
  //
  toJSON() {
    return {
      id: this.#id,
      title: this.#title,
      priority: this.#priority,
      due: this.#due ?? null,
      tags: this.tags,
      done: this.#done,
    }
  }
}
