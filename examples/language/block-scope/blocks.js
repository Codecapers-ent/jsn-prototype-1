// Shows let and const living only inside their block while var belongs to the function.
function scopes() {
  var functionScoped = "var: start"
  let blockScoped = "let: start"
  if (true) {
    var functionScoped = "var: changed in block"
    let blockScoped = "let: only in block"
    console.log(functionScoped, "|", blockScoped)
  }
  console.log(functionScoped, "|", blockScoped)
}
scopes()

{
  const hidden = "inside a bare block"
  console.log(hidden)
}
console.log("outside, hidden is", typeof hidden)

const name = "outer"
{
  const name = "middle"
  {
    const name = "inner"
    console.log(name)
  }
  console.log(name)
}
console.log(name)

for (var loopVar = 0; loopVar < 3; loopVar++) {}
console.log("var loop counter after loop:", loopVar)
for (let loopLet = 0; loopLet < 3; loopLet++) {}
console.log("let loop counter after loop:", typeof loopLet)

switch (2) {
  case 1: {
    const result = "one"
    console.log(result)
    break
  }
  case 2: {
    const result = "two"
    console.log(result)
    break
  }
}

{
  function blockFunction() {
    return "block function"
  }
  console.log(blockFunction())
}
console.log("in a module a function declared in a block stays there:", typeof blockFunction)
