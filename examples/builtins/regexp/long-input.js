// Repeats of one character, such as \p{L}+ or .*, over inputs of a million characters.
const letters = "a".repeat(1_000_000);
console.log(/^\p{L}+$/u.test(letters));
console.log(/^[a-z]+?$/.test(letters));
console.log(/^.*b/.test(letters));
const mixed = "x".repeat(500_000) + "\u{1F600}" + "y";
console.log(/^.+y$/u.exec(mixed)[0].length);
console.log(/(?<=x{3})\u{1F600}/u.exec(mixed).index);
