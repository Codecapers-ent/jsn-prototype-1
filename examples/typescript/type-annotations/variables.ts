//
// Declares variables with type annotations, which jsn erases: `var`, `let` and `const`, with and
// without a value, several in one declaration, destructuring patterns and the binding of a loop.
//

let total: number = 0;
const greeting: string = "hello";
var started: Date = new Date(0);
let pending: string;

for (let index: number = 1; index <= 3; index += 1) {
    total += index;
}
pending = greeting + " world";

const [first, second]: any = [10, 20];
const { width, height }: any = { width: 4, height: 5 };
let left: number = 1, right: number = 2, unset: any;

console.log(total, greeting, pending);
console.log(started.getTime());
console.log(first + second, width * height);
console.log(left + right, unset);

function average(values: any): number {
    let sum: number = 0;
    for (const value of values) {
        sum += value;
    }
    const count: number = values.length;
    return sum / count;
}

console.log(average([2, 4, 9]));
