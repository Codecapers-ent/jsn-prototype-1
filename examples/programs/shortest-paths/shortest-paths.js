//
// Sorts with a binary-heap priority queue, then runs Dijkstra's algorithm on a small road map:
// distances from one town to every other, the routes, an unreachable town, a directed graph and
// edges the graph refuses.
//

import { PriorityQueue } from "./lib/priority-queue.js"
import { Graph } from "./lib/graph.js"
import { shortestPaths, pathTo } from "./lib/dijkstra.js"

//
// The road map: one road per line, with its length in kilometres. Island has no road.
//
const roads = `
# from to km
Ashford Brookfield 7
Ashford Carlton 9
Ashford Fairview 14
Brookfield Carlton 10
Brookfield Dunmore 15
Carlton Dunmore 11
Carlton Fairview 2
Dunmore Eastwood 6
Eastwood Fairview 9
Fairview Glenrock 3
Glenrock Eastwood 4
Island
`

const numbers = new PriorityQueue((left, right) => left - right)
for (const value of [42, 7, 19, 3, 88, 3, 51, 0, -4, 16]) {
  numbers.push(value)
}
console.log(`heap sort: ${[...numbers.drain()].join(" ")}`)
const words = new PriorityQueue((left, right) => {
  if (left.length !== right.length) {
    return right.length - left.length
  }
  return Number(left > right) - Number(left < right)
})
for (const word of ["fig", "banana", "kiwi", "apple", "plum", "cherry"]) {
  words.push(word)
}
console.log(`longest first: ${[...words.drain()].join(" ")}`)
console.log(`pop on an empty queue: ${words.pop()}`)

const map = Graph.parse(roads)
const fromAshford = shortestPaths(map, "Ashford")
console.log("")
console.log(`from Ashford (${fromAshford.visits} towns settled):`)
for (const town of map.nodes()) {
  const distance = fromAshford.distances.get(town)
  const route = pathTo(fromAshford, town)
  let description = "unreachable"
  if (route.length > 0) {
    description = route.join(" -> ")
  }
  console.log(`  ${town.padEnd(10)} ${String(distance).padStart(8)} km  ${description}`)
}

const fromEastwood = shortestPaths(map, "Eastwood")
console.log("")
const eastwoodRoute = pathTo(fromEastwood, "Brookfield").join(" -> ")
const eastwoodDistance = fromEastwood.distances.get("Brookfield")
console.log(`Eastwood to Brookfield: ${eastwoodRoute}, ${eastwoodDistance} km`)

const oneWay = Graph.parse(
  `
  start middle 1
  middle finish 1
  start finish 5
  finish start 1
  `,
  {
    directed: true,
  },
)
const forward = shortestPaths(oneWay, "start")
const backward = shortestPaths(oneWay, "finish")
console.log("")
const forwardRoute = pathTo(forward, "finish").join(" -> ")
console.log(`one way, start to finish: ${forwardRoute} (${forward.distances.get("finish")})`)
const backwardRoute = pathTo(backward, "middle").join(" -> ")
console.log(`one way, finish to middle: ${backwardRoute} (${backward.distances.get("middle")})`)

console.log("")
for (const [from, to, weight] of [
  ["a", "b", -1],
  ["a", "b", Infinity],
  ["a", "b", Number.NaN],
]) {
  try {
    new Graph().addEdge(from, to, weight)
  } catch (error) {
    console.log(`${error.name}: ${error.message}`)
  }
}
try {
  shortestPaths(map, "Atlantis")
} catch (error) {
  console.log(`${error.name}: ${error.message}`)
}
