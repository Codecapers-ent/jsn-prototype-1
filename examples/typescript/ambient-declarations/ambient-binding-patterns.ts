//
// Uses ambient variables that bind array and object patterns, which jsn erases: holes, a rest
// element, a renamed property, a nested pattern and a rest property, each with a type. They
// describe values the program gets from elsewhere, so it only checks them with `typeof`, which
// works whether or not the value exists.
//

declare var [first, , third, ...others]: number[];
declare let { width, height: tall, ...rest }: { width: number; height: number; depth: number };
declare const [{ name }, [inner]]: [{ name: string }, [boolean]];

const found = [typeof first, typeof third, typeof others, typeof width, typeof tall];
console.log("declared:", found.join(" "));
console.log("rest:", typeof rest, "name:", typeof name, "inner:", typeof inner);
