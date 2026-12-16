// The non-null assertion `!` after an expression tells TypeScript that the value is neither null
// nor undefined. TypeScript erases it, so it checks nothing at run time.

const ages: Map<string, number> = new Map();
ages.set("oak", 36);
ages.set("elm", 41);

console.log("oak", ages.get("oak")! + 1);
console.log("elm", ages.get("elm")!.toFixed(1));

interface Node {
  value: number;
  next?: Node;
}

const list: Node = { value: 1, next: { value: 2, next: { value: 3 } } };
console.log("third", list.next!.next!.value);

let count: number | undefined = 1;
count! += 10;
console.log("count", count);

const words: string[] = ["alpha", "beta"];
const first = words.find(function (word) {
  return word.startsWith("b");
})!;
console.log("found", first);

// A `!` on the next line starts a new expression, so here it negates.
const flag = true;
let negated: boolean = false;
negated = flag
!flag;
console.log("negated", negated);
