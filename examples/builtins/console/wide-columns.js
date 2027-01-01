//
// Characters that take two columns, or none, in a table and in the columns of a long array.
//
console.table([{ "名前": "日本", count: 1 }, { "名前": "a", count: 22 }]);
console.log(Array.from({ length: 30 }, (_, index) => "日本".repeat(index % 4)));
console.log(Array.from({ length: 12 }, (_, index) => (index % 2 === 0 ? "e\u0301" : "👍🏽") + index));
console.log(Array.from({ length: 8 }, (_, index) => "x" + "\u0301".repeat(index * 20)));
