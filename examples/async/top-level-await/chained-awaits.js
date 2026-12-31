//
// Awaits the result of an await many times over at the top level of a module: in a block, in each
// part of a for loop and in the class a class extends. The await expressions make each line long,
// and the program holds the text of each such line for node's warning on an unsettled await.
//

class Base {}

{
  console.log(await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await "block")
}

for (let index = await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await 0; index < await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await 2; index += await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await 1) {
  console.log(await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await `loop ${index}`)
}

class Derived extends (await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await await Base) {}

console.log(new Derived() instanceof Base)
