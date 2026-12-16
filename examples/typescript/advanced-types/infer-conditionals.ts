//
// Uses `infer` with a constraint as the checked type of a conditional type in brackets after
// `extends`, which jsn erases: in `T extends (infer U extends number ? 1 : 0) ? A : B` the `?`
// after the constraint starts the inner conditional type, while in
// `T extends [infer H extends number, ...unknown[]] ? H : 0` the constraint ends at the `,`.
//

type Flag<T> = T extends (infer U extends number ? 1 : 0) ? "matched" : "missed";
type Head<T> = T extends [infer H extends number, ...unknown[]] ? H : 0;

const flag: Flag<1> = "missed";
const head: Head<[3, "x"]> = 3;
const words: string[] = ["a", "b"];
console.log(flag, head, words.length > 1 ? "many" : "one");
