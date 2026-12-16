// Arrow functions with typed parameters, optional parameters, defaults, typed rest parameters
// and return types. TypeScript erases every type and `?`, so each function keeps the length
// and the behaviour of the arrow function left after erasing them.

const add = (a: number, b: number): number => a + b;
console.log("add", add(2, 3), add.length);

const greet = (name?: string): string => "hello " + (name ?? "there");
console.log(greet(), "/", greet("world"), greet.length);

const scale = (value: number, factor: number = 2): number => value * factor;
console.log("scale", scale(5), scale(5, 3), scale.length);

const total = (...values: number[]): number => values.reduce((sum, value) => sum + value, 0);
console.log("total", total(1, 2, 3, 4), total.length);

const area = ({ width, height }: { width: number; height: number }): number => width * height;
console.log("area", area({ width: 3, height: 4 }));

const swap = ([first, second]: [string, string]): [string, string] => [second, first];
console.log("swap", swap(["a", "b"]));

const isEven = (value: number): value is number => value % 2 === 0;
console.log("even numbers", [1, 2, 3, 4].filter(isEven));

const describe = (value: number): { value: number; sign: string } => ({
  value,
  sign: value < 0 ? "negative" : "positive",
});
console.log("describe", describe(-3));

const adder = (a: number) => (b: number): number => a + b;
console.log("curried", adder(10)(5));

const apply = (f: (value: number) => number, value: number): number => f(value);
console.log("apply", apply((value: number): number => value * value, 7));
