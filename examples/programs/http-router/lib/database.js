//
// A simulated database of users. Each operation resolves on a timer of its own length, the way a
// real database returns its results after a delay, so requests that run at once finish in the
// order their delays add up to.
//

//
// The delay of each operation in milliseconds. Writes take longer than reads, and the gaps are
// a second wide so the order of requests never depends on how fast the machine is.
//
export const delays = {
  read: 20,
  write: 1000,
}

//
// Resolves to the value after the delay in milliseconds.
//
function later(milliseconds, value) {
  return new Promise((resolve) => {
    setTimeout(() => {
      resolve(value)
    }, milliseconds)
  })
}

//
// Users by id, with the next id to give out.
//
export class UserStore {
  //
  // Every user by id.
  //
  #users = new Map()

  //
  // The id the next user gets.
  //
  #nextId = 1

  //
  // Resolves to the user of the id, or undefined.
  //
  find(id) {
    return later(delays.read, this.#users.get(id))
  }

  //
  // Resolves to every user, by id.
  //
  list() {
    return later(delays.read, [...this.#users.values()])
  }

  //
  // Stores a new user with the name and resolves to it.
  //
  async create(name) {
    await later(delays.write)
    const user = {
      id: this.#nextId,
      name,
    }
    this.#nextId += 1
    this.#users.set(user.id, user)
    return user
  }

  //
  // Removes the user of the id and resolves to whether there was one.
  //
  async remove(id) {
    await later(delays.write)
    return this.#users.delete(id)
  }
}
