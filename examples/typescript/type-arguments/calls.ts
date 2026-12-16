// Type arguments in calls, `new` expressions and tagged templates, which jsn erases, beside
// comparisons with `<` and `>` that stay comparisons.

function identity<T>(value: T): T {
  return value;
}

function pair<A, B>(first: A, second: B): [A, B] {
  return [first, second];
}

function tag<T>(strings: TemplateStringsArray, ...values: T[]): string {
  return strings.raw.join("|") + " " + values.join(",");
}

class Stack<T> {
  items: T[] = [];

  push(item: T): this {
    this.items.push(item);
    return this;
  }

  map<U>(convert: (item: T) => U): Stack<U> {
    const result = new Stack<U>();
    for (const item of this.items) {
      result.push(convert(item));
    }
    return result;
  }
}

const counts = new Map<string, number>([["a", 1], ["b", 2]]);
console.log(counts.get("b"));

const numbers = new Stack<number>().push(1).push(2).push(3);
const labels = numbers.map<string>((n) => `#${n}`);
console.log(labels.items.join(" "));

console.log(identity<number[]>([1, 2]).length);
console.log(identity<Array<Array<number>>>([[1], [2, 3]]).flat().length);
console.log(pair<string, { size: number }>("box", { size: 3 }));
console.log(identity<(n: number) => number>((n) => n * 2)(21));
console.log(tag<number>`a${1}b${2}c`);

const optional: { read?<T>(value: T): T } = { read: identity };
console.log(optional.read?.<string>("chained"));

const list = new Array<number>();
list.push(4);
console.log(list, new Set<string>(["x", "x", "y"]).size);

const a = 1;
const b = 2;
const c = 3;
console.log(a < b, b > c, a < b == b > c);
console.log(a < b && c > b);
for (let i = 0; i < 2; i++) {
  console.log(i < c ? "less" : "more");
}

const empty = new Set<number>;
console.log(empty.size);
