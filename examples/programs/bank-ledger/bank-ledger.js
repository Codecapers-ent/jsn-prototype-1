//
// Runs a day of a small bank's ledger with amounts in BigInt cents: deposits, transfers, refused
// transactions, interest rounded half to even, a balance too large for a Number to hold exactly,
// and a statement and trial balance at the end.
//

import { Ledger, LedgerError } from "./lib/ledger.js"
import { parseCents, formatCents, divideRoundingHalfEven } from "./lib/money.js"

const ledger = new Ledger()
ledger.open("bank", parseCents("10,000,000,000,000,000.00"))
ledger.open("alice", parseCents("50.00"))
ledger.open("bob")
ledger.open("vault")

//
// Runs the step, printing its description and either "ok" or the LedgerError it threw.
//
function attempt(description, step) {
  try {
    step()
    console.log(`ok      ${description}`)
  } catch (error) {
    if (!(error instanceof LedgerError)) {
      throw error
    }
    console.log(`refused ${description}: ${error.message}`)
  }
}

attempt("deposit 1,250.75 for alice", () => {
  ledger.transfer("cash", "alice", parseCents("1,250.75"), "deposit")
})
attempt("deposit 99.99 for bob", () => {
  ledger.transfer("cash", "bob", parseCents("99.99"), "deposit")
})
attempt("alice pays bob 300.10", () => {
  ledger.transfer("alice", "bob", parseCents("300.10"))
})
attempt("bob pays alice 500.00", () => {
  ledger.transfer("bob", "alice", parseCents("500"))
})
attempt("alice overdraws by 40.00", () => {
  ledger.transfer("alice", "bob", parseCents("990.65"))
})
attempt("alice overdraws past her limit", () => {
  ledger.transfer("alice", "bob", parseCents("10.01"))
})
attempt("a transfer of nothing", () => {
  ledger.transfer("bob", "alice", 0n)
})
attempt("postings that do not balance", () => {
  ledger.transact("broken", [
    ["alice", 5n],
    ["bob", -4n],
  ])
})
attempt("a transfer to a missing account", () => {
  ledger.transfer("bob", "carol", 1n)
})
attempt("open alice twice", () => {
  ledger.open("alice")
})

const hugeDeposit = parseCents("90,071,992,547,409.93")
attempt("deposit 90,071,992,547,409.93 in the vault", () => {
  ledger.transfer("cash", "vault", hugeDeposit, "deposit")
})
const vaultCents = ledger.account("vault").balance
console.log(`vault cents as a BigInt: ${vaultCents}`)
console.log(`the same as a Number:    ${Number(vaultCents)}`)
console.log(`a Number would lose a cent: ${BigInt(Number(vaultCents)) !== vaultCents}`)

console.log("")
console.log("interest at 1.25% (125 basis points):")
for (const [name, interest] of ledger.payInterest("bank", 125n)) {
  console.log(`  ${name.padEnd(6)} ${formatCents(interest).padStart(24)}`)
}

console.log("")
console.log("rounding half to even:")
for (const [numerator, denominator] of [
  [25n, 10n],
  [35n, 10n],
  [-25n, 10n],
  [-35n, 10n],
  [26n, 10n],
  [-24n, 10n],
]) {
  const rounded = divideRoundingHalfEven(numerator, denominator)
  console.log(`  ${numerator}/${denominator} = ${rounded} (truncated ${numerator / denominator})`)
}

console.log("")
console.log("balances:")
for (const account of ledger.accounts()) {
  console.log(`  ${account.name.padEnd(6)} ${formatCents(account.balance).padStart(26)}`)
}
console.log(`total of every balance: ${formatCents(ledger.totalOfBalances())}`)

console.log("")
console.log("statement for alice:")
let running = 0n
for (const { description, cents } of ledger.account("alice").entries) {
  running += cents
  const columns = [
    description.padEnd(32),
    formatCents(cents).padStart(10),
    formatCents(running).padStart(10),
  ]
  console.log(`  ${columns.join(" ")}`)
}

console.log("")
const lastTransaction = ledger.journal.at(-1)
console.log(`journal: ${ledger.journal.length} transactions`)
console.log(`the last transaction: ${lastTransaction.description}`)
console.log(`parse and format round trip: ${formatCents(parseCents("-1,234,567.8"))}`)
try {
  parseCents("12.345")
} catch (error) {
  console.log(`${error.name}: ${error.message}`)
}
try {
  console.log(vaultCents + 1)
} catch (error) {
  console.log(`mixing a BigInt and a Number throws a ${error.name}`)
}
console.log(`typeof ${typeof vaultCents}, 2 ** 64 = ${2n ** 64n}`)
console.log(`7 / 2 = ${7n / 2n}, -7 % 3 = ${-7n % 3n}`)
console.log(`BigInt.asUintN(8, 257n) = ${BigInt.asUintN(8, 257n)}`)
console.log(`BigInt.asIntN(8, 255n) = ${BigInt.asIntN(8, 255n)}`)
console.log(`1n < 2 is ${1n < 2}, 2n == 2 is ${2n == 2}, 2n === 2 is ${2n === 2}`)
