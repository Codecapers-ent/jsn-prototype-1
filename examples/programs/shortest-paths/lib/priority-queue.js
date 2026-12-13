//
// A priority queue on a binary heap kept in an array. The comparator decides the order, so the
// same queue serves as a min-heap for Dijkstra's algorithm and for sorting.
//

//
// A binary heap: the item at index 0 is the one the comparator puts first.
//
export class PriorityQueue {
  //
  // The items in heap order: each item comes before its two children at 2i + 1 and 2i + 2.
  //
  #heap = []

  //
  // Returns a negative number when the first item goes before the second.
  //
  #compare

  //
  // Creates an empty queue ordered by the comparator.
  //
  constructor(compare) {
    this.#compare = compare
  }

  //
  // The number of items in the queue.
  //
  get size() {
    return this.#heap.length
  }

  //
  // Adds the item, moving it up past every parent it goes before.
  //
  push(item) {
    const heap = this.#heap
    heap.push(item)
    let index = heap.length - 1
    while (index > 0) {
      const parent = (index - 1) >> 1
      if (this.#compare(heap[index], heap[parent]) >= 0) {
        break
      }
      ;[heap[index], heap[parent]] = [heap[parent], heap[index]]
      index = parent
    }
  }

  //
  // Removes and returns the first item, or undefined when the queue is empty.
  //
  pop() {
    const heap = this.#heap
    if (heap.length === 0) {
      return undefined
    }
    const first = heap[0]
    const last = heap.pop()
    if (heap.length > 0) {
      heap[0] = last
      this.#siftDown(0)
    }
    return first
  }

  //
  // Moves the item at the index down past every child that goes before it.
  //
  #siftDown(start) {
    const heap = this.#heap
    let index = start
    while (true) {
      const left = 2 * index + 1
      const right = left + 1
      let smallest = index
      if (left < heap.length && this.#compare(heap[left], heap[smallest]) < 0) {
        smallest = left
      }
      if (right < heap.length && this.#compare(heap[right], heap[smallest]) < 0) {
        smallest = right
      }
      if (smallest === index) {
        return
      }
      ;[heap[index], heap[smallest]] = [heap[smallest], heap[index]]
      index = smallest
    }
  }

  //
  // Yields the items in order, emptying the queue.
  //
  *drain() {
    while (this.size > 0) {
      yield this.pop()
    }
  }
}
