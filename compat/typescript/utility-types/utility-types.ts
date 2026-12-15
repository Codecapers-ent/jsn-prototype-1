// Partial, Required, Readonly, Record, Pick, Omit and other utility types
//
// Utility Types: the built-in generic types are erased.

interface Todo { title: string; done: boolean; tags?: string[] }

function update(todo: Todo, change: Partial<Todo>): Readonly<Todo> {
  return Object.freeze({ ...todo, ...change })
}

const byName: Record<"home" | "work", Pick<Todo, "title">> = {
  home: { title: "Laundry" },
  work: { title: "Report" },
}
const preview: Omit<Todo, "tags"> = { title: "Read", done: false }
const done: Required<Todo> = { ...preview, done: true, tags: [] }
const status: NonNullable<string | null> = "ok"
const parameters: Parameters<typeof update>["length"] = 2

const updated = update(done, { done: false })
console.log(updated.done, Object.isFrozen(updated), byName.work.title, status, parameters)
