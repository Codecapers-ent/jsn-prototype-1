//
// Keeps accounts and moves money between them by double entry: every transaction posts amounts
// that add up to zero, so the total of all balances never changes except by deposits and
// withdrawals through the cash account.
//

import { Account } from "./account.js"
import { formatCents, divideRoundingHalfEven } from "./money.js"

//
// An error for a transaction the ledger refuses, so callers can tell it from a bug.
//
export class LedgerError extends Error {
  //
  // Creates the error with the name LedgerError.
  //
  constructor(message) {
    super(message)
    this.name = "LedgerError"
  }
}

//
// Accounts by name and the journal of every transaction.
//
export class Ledger {
  //
  // Every account by name. The cash account stands for money outside the bank, so its balance
  // is the negative of every deposit.
  //
  #accounts = new Map([["cash", new Account("cash", 10n ** 30n)]])

  //
  // Every transaction in order: entries of number, description and postings.
  //
  journal = []

  //
  // Opens an account and returns it. Throws a LedgerError for a name already in use.
  //
  open(name, overdraftLimit) {
    if (this.#accounts.has(name)) {
      throw new LedgerError(`an account named ${name} already exists`)
    }
    const account = new Account(name, overdraftLimit)
    this.#accounts.set(name, account)
    return account
  }

  //
  // Returns the account of the name. Throws a LedgerError when there is none.
  //
  account(name) {
    const account = this.#accounts.get(name)
    if (account === undefined) {
      throw new LedgerError(`no account is named ${name}`)
    }
    return account
  }

  //
  // Posts a transaction of [account name, cents] postings that add up to zero. Throws a
  // LedgerError, and posts none of them, when they do not add up or an account would go past
  // its overdraft limit.
  //
  transact(description, postings) {
    const total = postings.reduce((sum, [, cents]) => sum + cents, 0n)
    if (total !== 0n) {
      throw new LedgerError(`the postings of "${description}" add up to ${formatCents(total)}`)
    }
    for (const [name, cents] of postings) {
      const account = this.account(name)
      if (cents < 0n && !account.canPay(-cents)) {
        throw new LedgerError(`${name} cannot pay ${formatCents(-cents)} for "${description}"`)
      }
    }
    for (const [name, cents] of postings) {
      this.account(name).post(description, cents)
    }
    this.journal.push({
      number: this.journal.length + 1,
      description,
      postings,
    })
  }

  //
  // Moves the cents from one account to another.
  //
  transfer(source, target, cents, description = `transfer ${source} to ${target}`) {
    if (cents <= 0n) {
      throw new LedgerError("a transfer must move a positive amount")
    }
    this.transact(description, [
      [source, -cents],
      [target, cents],
    ])
  }

  //
  // Pays interest at the rate in basis points (hundredths of a percent) on every positive balance
  // except cash, from the bank's own account, rounding each payment half to even.
  //
  payInterest(bank, basisPoints) {
    const payments = []
    for (const account of this.#accounts.values()) {
      if (account.name === "cash" || account.name === bank || account.balance <= 0n) {
        continue
      }
      const interest = divideRoundingHalfEven(account.balance * basisPoints, 10000n)
      if (interest > 0n) {
        this.transfer(bank, account.name, interest, `interest at ${basisPoints} basis points`)
        payments.push([account.name, interest])
      }
    }
    return payments
  }

  //
  // Yields every account in the order they were opened.
  //
  *accounts() {
    yield* this.#accounts.values()
  }

  //
  // Returns the sum of every balance, cash included, which double entry keeps at zero.
  //
  totalOfBalances() {
    let total = 0n
    for (const account of this.#accounts.values()) {
      total += account.balance
    }
    return total
  }
}
