// Type assertions with `as`, `as const` and `satisfies`. TypeScript erases each of them and
// leaves the expression before it, so they change no value.

interface Point {
  x: number;
  y: number;
}

const raw: unknown = JSON.parse('{"x": 3, "y": 4}');
const point = raw as Point;
console.log("distance", Math.sqrt(point.x * point.x + point.y * point.y));

const directions = ["north", "east", "south", "west"] as const;
console.log("directions", directions.length, directions[1]);

const settings = { retries: 3, verbose: false } satisfies Record<string, number | boolean>;
console.log("retries", settings.retries + 1, "verbose", settings.verbose);

const text = (42 as unknown) as string;
console.log("double assertion keeps the value", typeof text, text);

// `as` binds as tightly as `<`, so it applies to the whole sum here.
const sum = 1 + 2 as number;
console.log("sum", sum);

let target: unknown = 0;
(target as number) = 5;
console.log("assigned through an assertion", target);

const labels: Map<string, string> = new Map([["a", "apple"]]);
const label = labels.get("a") as string;
console.log("label", label.toUpperCase());
