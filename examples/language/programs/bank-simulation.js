// Simulates a bank with accounts, transfers, interest and an audit log, all in whole cents.
class InsufficientFunds extends Error {
  constructor(account, amount) {
    super(`account ${account.id} cannot pay ${formatCents(amount)}`)
    this.name = "InsufficientFunds"
  }
}

function formatCents(cents) {
  const sign = cents < 0 ? "-" : ""
  const absolute = Math.abs(cents)
  const whole = Math.floor(absolute / 100)
  const fraction = String(absolute % 100).padStart(2, "0")
  let grouped = String(whole)
  for (let position = grouped.length - 3; position > 0; position -= 3) {
    grouped = grouped.slice(0, position) + "," + grouped.slice(position)
  }
  return `${sign}$${grouped}.${fraction}`
}

class Account {
  static #nextId = 1000
  #cents = 0

  constructor(owner, kind = "checking") {
    this.id = Account.#nextId++
    this.owner = owner
    this.kind = kind
  }

  get balance() {
    return this.#cents
  }

  deposit(cents) {
    if (!Number.isInteger(cents) || cents <= 0) {
      throw new RangeError(`invalid deposit ${cents}`)
    }
    this.#cents += cents
  }

  withdraw(cents) {
    if (cents > this.#cents) {
      throw new InsufficientFunds(this, cents)
    }
    this.#cents -= cents
  }
}

class Bank {
  accounts = new Map()
  log = []

  open(owner, kind, initialCents = 0) {
    const account = new Account(owner, kind)
    this.accounts.set(account.id, account)
    if (initialCents > 0) {
      account.deposit(initialCents)
    }
    this.log.push(`open ${account.id} for ${owner}`)
    return account
  }

  transfer(fromId, toId, cents) {
    const from = this.accounts.get(fromId)
    const to = this.accounts.get(toId)
    try {
      from.withdraw(cents)
      to.deposit(cents)
      this.log.push(`transfer ${formatCents(cents)} ${fromId}->${toId}`)
      return true
    } catch (error) {
      this.log.push(`failed: ${error.message}`)
      return false
    }
  }

  applyInterest(ratePercent) {
    for (const account of this.accounts.values()) {
      if (account.kind === "savings" && account.balance > 0) {
        const interest = Math.round((account.balance * ratePercent) / 100)
        account.deposit(interest)
        this.log.push(`interest ${formatCents(interest)} to ${account.id}`)
      }
    }
  }

  get totalCents() {
    let total = 0
    for (const { balance } of this.accounts.values()) {
      total += balance
    }
    return total
  }

  statement() {
    return [...this.accounts.values()]
      .sort((first, second) => second.balance - first.balance)
      .map(account => `${account.id} ${account.owner.padEnd(6)} ${account.kind.padEnd(9)} ${formatCents(account.balance).padStart(12)}`)
  }
}

const bank = new Bank()
const aria = bank.open("Aria", "checking", 150_000)
const ben = bank.open("Ben", "savings", 2_500_075)
const cy = bank.open("Cy", "savings")

bank.transfer(aria.id, cy.id, 49_999)
bank.transfer(cy.id, ben.id, 100_000)
bank.transfer(ben.id, aria.id, 1)
for (let month = 1; month <= 3; month++) {
  bank.applyInterest(1.5)
}
try {
  aria.deposit(-5)
} catch (error) {
  bank.log.push(`refused: ${error.message}`)
}

for (const line of bank.statement()) {
  console.log(line)
}
console.log("total held:", formatCents(bank.totalCents))
console.log("log:")
for (const entry of bank.log) {
  console.log(" ", entry)
}
