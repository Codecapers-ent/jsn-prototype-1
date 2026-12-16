// Generic arrow functions, async arrow functions with types, and arrow functions with a return
// type inside a conditional expression.

const identity = <T,>(value: T): T => value;
console.log("identity", identity(5), identity("text"));

const pair = <A, B>(first: A, second: B): [A, B] => [first, second];
console.log("pair", pair(1, "one"));

const longest = <T extends { length: number }>(a: T, b: T): T => (a.length >= b.length ? a : b);
console.log("longest", longest("apple", "fig"), longest([1, 2], [3]));

const fallback = <T,>(value: T | undefined, otherwise: T): T => value ?? otherwise;
console.log("fallback", fallback(undefined, 9), fallback(3, 9));

const double = async (value: number): Promise<number> => value * 2;
const maybe = async (value?: number) => value ?? -1;

const useSquare = true;
const transform = useSquare
  ? (value: number): number => value * value
  : (value: number): number => value + 1;
console.log("transform", transform(6));

const pick = (value: number) => (value > 0 ? (value) : -value);
console.log("pick", pick(-4), pick(4));

async function main(): Promise<void> {
  console.log("double", await double(21));
  console.log("maybe", await maybe(), await maybe(7));
}

main();
