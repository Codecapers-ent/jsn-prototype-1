// Keeps state in private fields and methods, checks for them with #name in, and uses static privates.
class BankAccount {
  #balance = 0
  #history = []
  static #accounts = 0
  static #nextNumber() {
    return ++BankAccount.#accounts
  }

  constructor(owner) {
    this.owner = owner
    this.number = BankAccount.#nextNumber()
  }

  #record(kind, amount) {
    this.#history.push(`${kind} ${amount}`)
  }

  deposit(amount) {
    this.#balance += amount
    this.#record("deposit", amount)
    return this
  }

  withdraw(amount) {
    if (amount > this.#balance) {
      throw new Error(`insufficient funds in account ${this.number}`)
    }
    this.#balance -= amount
    this.#record("withdraw", amount)
    return this
  }

  get balance() {
    return this.#balance
  }

  get #summary() {
    return `${this.owner}: ${this.#history.join(", ")}`
  }

  report() {
    return this.#summary
  }

  static isAccount(value) {
    return #balance in value
  }

  hasSameBalance(other) {
    return this.#balance === other.#balance
  }
}

const savings = new BankAccount("Noor").deposit(100).withdraw(30)
const checking = new BankAccount("Theo").deposit(70)
console.log(savings.balance, checking.balance, savings.number, checking.number)
console.log(savings.report())
console.log("same balance:", savings.hasSameBalance(checking))
console.log("private fields are hidden:", Object.keys(savings).join(","), savings["#balance"])
console.log("brand check:", BankAccount.isAccount(savings), BankAccount.isAccount({ balance: 1 }))
try {
  checking.withdraw(500)
} catch (error) {
  console.log(error.message)
}
try {
  savings.hasSameBalance({})
} catch (error) {
  console.log("reading a private field of another object throws", error.name)
}

class Counter {
  #count = 0
  increment = () => ++this.#count
}
const counter = new Counter()
const increment = counter.increment
increment()
console.log("arrow field keeps this:", increment())
