// Implements a doubly linked list class that is iterable, with insertion, removal and reversal.
class ListNode {
  constructor(value) {
    this.value = value
    this.previous = null
    this.next = null
  }
}

class LinkedList {
  #head = null
  #tail = null
  #size = 0

  static from(iterable) {
    const list = new LinkedList()
    for (const value of iterable) {
      list.push(value)
    }
    return list
  }

  get size() {
    return this.#size
  }

  push(value) {
    const node = new ListNode(value)
    if (this.#tail === null) {
      this.#head = this.#tail = node
    } else {
      node.previous = this.#tail
      this.#tail.next = node
      this.#tail = node
    }
    this.#size++
    return this
  }

  unshift(value) {
    const node = new ListNode(value)
    if (this.#head === null) {
      this.#head = this.#tail = node
    } else {
      node.next = this.#head
      this.#head.previous = node
      this.#head = node
    }
    this.#size++
    return this
  }

  #unlink(node) {
    if (node.previous) {
      node.previous.next = node.next
    } else {
      this.#head = node.next
    }
    if (node.next) {
      node.next.previous = node.previous
    } else {
      this.#tail = node.previous
    }
    this.#size--
    return node.value
  }

  pop() {
    return this.#tail === null ? undefined : this.#unlink(this.#tail)
  }

  shift() {
    return this.#head === null ? undefined : this.#unlink(this.#head)
  }

  remove(predicate) {
    let removed = 0
    for (let node = this.#head; node !== null; node = node.next) {
      if (predicate(node.value)) {
        this.#unlink(node)
        removed++
      }
    }
    return removed
  }

  insertAfter(target, value) {
    for (let node = this.#head; node !== null; node = node.next) {
      if (node.value === target) {
        if (node === this.#tail) {
          return this.push(value)
        }
        const inserted = new ListNode(value)
        inserted.previous = node
        inserted.next = node.next
        node.next.previous = inserted
        node.next = inserted
        this.#size++
        return this
      }
    }
    throw new Error(`${target} is not in the list`)
  }

  reverse() {
    let node = this.#head
    ;[this.#head, this.#tail] = [this.#tail, this.#head]
    while (node !== null) {
      ;[node.previous, node.next] = [node.next, node.previous]
      node = node.previous
    }
    return this
  }

  at(index) {
    let node = index >= 0 ? this.#head : this.#tail
    let steps = index >= 0 ? index : -index - 1
    while (node !== null && steps-- > 0) {
      node = index >= 0 ? node.next : node.previous
    }
    return node?.value
  }

  *[Symbol.iterator]() {
    for (let node = this.#head; node !== null; node = node.next) {
      yield node.value
    }
  }

  *backwards() {
    for (let node = this.#tail; node !== null; node = node.previous) {
      yield node.value
    }
  }

  toString() {
    return `[${[...this].join(" <-> ")}]`
  }
}

const list = LinkedList.from([3, 5, 8])
list.push(13).unshift(2).unshift(1)
console.log(`${list}`, "size", list.size)
console.log("backwards:", [...list.backwards()].join(" "))
console.log("at:", list.at(0), list.at(3), list.at(-1), list.at(-2), list.at(99))
list.insertAfter(3, 4).insertAfter(13, 21)
console.log(`${list}`)
console.log("removed evens:", list.remove(value => value % 2 === 0), `${list}`)
console.log("pop and shift:", list.pop(), list.shift(), `${list}`)
console.log("reversed:", `${list.reverse()}`, "and back:", [...list.backwards()].join(" "))
try {
  list.insertAfter(100, 1)
} catch (error) {
  console.log(error.message)
}
const empty = new LinkedList()
console.log(`${empty}`, empty.pop(), empty.shift(), empty.size, [...empty.reverse()].length)
console.log("sum by reduce over spread:", [...LinkedList.from("12345")].reduce((sum, digit) => sum + Number(digit), 0))
