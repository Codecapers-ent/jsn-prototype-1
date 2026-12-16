//
// Uses array, tuple and generic types, which jsn erases: `T[]`, `Array<T>`, nested arrays,
// `readonly` arrays, tuples with optional, rest and labeled elements, and generic library types
// such as `Map`, `Set` and `Record` with their type arguments.
//

const primes: number[] = [2, 3, 5, 7];
const grid: number[][] = [[1, 2], [3, 4]];
const names: Array<string> = ["ada", "grace"];
const nested: Array<Array<number>> = [[1], [2, 3]];
const frozen: readonly number[] = [9, 8];

function total(values: readonly number[]): number {
    let sum: number = 0;
    for (const value of values) {
        sum += value;
    }
    return sum;
}

const pair: [string, number] = ["age", 36];
const optional: [string, number?] = ["alone"];
const rest: [string, ...number[]] = ["sum", 1, 2, 3];
const labeled: [name: string, count: number] = ["apples", 4];

function count_letters(words: string[]): Map<string, number> {
    const counts: Map<string, number> = new Map();
    for (const word of words) {
        counts.set(word[0], (counts.get(word[0]) || 0) + 1);
    }
    return counts;
}

const seen: Set<number> = new Set([1, 2, 2, 3]);
const scores: Record<string, number> = { ada: 3, grace: 5 };

console.log(total(primes), total(frozen), grid[1][0], names.join(" "), nested.length);
console.log(pair[0], pair[1], optional.length, rest.length, labeled[0], labeled[1]);
console.log([...count_letters(["apple", "avocado", "banana"]).entries()].join(" "));
console.log(seen.size, scores.ada + scores.grace);
