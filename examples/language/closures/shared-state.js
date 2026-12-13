// Shows closures that share one variable and see each other's changes.
function makeAccount() {
  let balance = 0
  const history = []
  function deposit(amount) {
    balance += amount
    history.push(`+${amount}`)
  }
  function withdraw(amount) {
    if (amount > balance) {
      history.push(`refused ${amount}`)
      return false
    }
    balance -= amount
    history.push(`-${amount}`)
    return true
  }
  function report() {
    return `balance ${balance} after ${history.join(", ")}`
  }
  return { deposit, withdraw, report }
}

const account = makeAccount()
account.deposit(50)
account.withdraw(20)
account.withdraw(100)
account.deposit(5)
console.log(account.report())

let shared = "before"
const readShared = () => shared
shared = "after"
console.log("a closure reads the current value:", readShared())

function outer() {
  let level = "outer"
  function middle() {
    let depth = 2
    function inner() {
      depth++
      return `${level} at depth ${depth}`
    }
    return inner
  }
  const inner = middle()
  level = "changed outer"
  return [inner(), inner()]
}
console.log(outer())
