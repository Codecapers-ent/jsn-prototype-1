//
// Keeps the tasks of a todo list by id, with an index from each tag to the ids that carry it, and
// an undo stack of the changes made.
//

import { Task } from "./task.js"

//
// The tasks of one todo list and the history of changes to them.
//
export class TaskList {
  //
  // Every task by its id, in the order they were added.
  //
  #tasks = new Map()

  //
  // The ids of the tasks that carry each tag.
  //
  #tagIndex = new Map()

  //
  // Functions that undo each change, the latest last.
  //
  #undoStack = []

  //
  // The id the next task gets.
  //
  #nextId = 1

  //
  // Functions called with a description of each change, such as the log of the session.
  //
  #listeners = []

  //
  // Adds the function to the ones called on each change.
  //
  onChange(listener) {
    this.#listeners.push(listener)
  }

  //
  // Calls every listener with the description.
  //
  #notify(description) {
    for (const listener of this.#listeners) {
      listener(description)
    }
  }

  //
  // The number of tasks.
  //
  get size() {
    return this.#tasks.size
  }

  //
  // Returns the task of the id. Throws a RangeError when no task has it.
  //
  get(id) {
    const task = this.#tasks.get(id)
    if (task === undefined) {
      throw new RangeError(`no task has the id ${id}`)
    }
    return task
  }

  //
  // Adds a task and returns it.
  //
  add(title, options) {
    const task = new Task(this.#nextId, title, options)
    this.#nextId += 1
    this.#tasks.set(task.id, task)
    this.#undoStack.push(() => {
      this.#tasks.delete(task.id)
      return `removed task ${task.id} again`
    })
    this.#notify(`added task ${task.id}`)
    return task
  }

  //
  // Removes the task of the id, with its tags.
  //
  remove(id) {
    const task = this.get(id)
    const tags = task.tags
    for (const tag of tags) {
      this.untag(id, tag, false)
    }
    this.#tasks.delete(id)
    this.#undoStack.push(() => {
      this.#tasks.set(id, task)
      for (const tag of tags) {
        this.tag(id, tag, false)
      }
      return `restored task ${id}`
    })
    this.#notify(`removed task ${id}`)
  }

  //
  // Marks the task of the id as done or not done.
  //
  setDone(id, value) {
    const task = this.get(id)
    if (!task.setDone(value)) {
      return
    }
    let state = "open"
    if (value) {
      state = "done"
    }
    this.#undoStack.push(() => {
      task.setDone(!value)
      return `task ${id} is no longer ${state}`
    })
    this.#notify(`task ${id} is ${state}`)
  }

  //
  // Adds the tag to the task of the id, and to the index. Records an undo step unless recordUndo
  // is false, which remove and undo use for the steps they make themselves.
  //
  tag(id, tag, recordUndo = true) {
    const task = this.get(id)
    if (!task.addTag(tag)) {
      return
    }
    if (!this.#tagIndex.has(tag)) {
      this.#tagIndex.set(tag, new Set())
    }
    this.#tagIndex.get(tag).add(id)
    if (recordUndo) {
      this.#undoStack.push(() => {
        this.untag(id, tag, false)
        return `took tag ${tag} off task ${id}`
      })
      this.#notify(`tagged task ${id} with ${tag}`)
    }
  }

  //
  // Takes the tag off the task of the id and out of the index, dropping a tag no task carries.
  //
  untag(id, tag, recordUndo = true) {
    const task = this.get(id)
    if (!task.removeTag(tag)) {
      return
    }
    const ids = this.#tagIndex.get(tag)
    ids.delete(id)
    if (ids.size === 0) {
      this.#tagIndex.delete(tag)
    }
    if (recordUndo) {
      this.#undoStack.push(() => {
        this.tag(id, tag, false)
        return `put tag ${tag} back on task ${id}`
      })
      this.#notify(`took tag ${tag} off task ${id}`)
    }
  }

  //
  // Undoes the latest change and returns what it did, or undefined when there is no change left.
  //
  undo() {
    const undoStep = this.#undoStack.pop()
    return undoStep?.()
  }

  //
  // Returns the tasks that carry the tag, sorted.
  //
  withTag(tag) {
    const ids = this.#tagIndex.get(tag) ?? new Set()
    return [...ids].map((id) => this.get(id)).sort(Task.compare)
  }

  //
  // Returns each tag with how many tasks carry it, most used first and then by name.
  //
  tagCounts() {
    return [...this.#tagIndex]
      .map(([tag, ids]) => [tag, ids.size])
      .sort(([leftTag, leftCount], [rightTag, rightCount]) => {
        if (leftCount !== rightCount) {
          return rightCount - leftCount
        }
        return Number(leftTag > rightTag) - Number(leftTag < rightTag)
      })
  }

  //
  // Yields the tasks in sorted order, so the list works with for of and spread.
  //
  *[Symbol.iterator]() {
    yield* [...this.#tasks.values()].sort(Task.compare)
  }

  //
  // Yields the tasks for which the test returns true, in sorted order.
  //
  *filter(test) {
    for (const task of this) {
      if (test(task)) {
        yield task
      }
    }
  }
}
