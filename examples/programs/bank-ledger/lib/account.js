//
// Defines an account of the ledger: an owner, a balance in BigInt cents, an overdraft limit and
// the entries that changed the balance.
//

//
// One account of the ledger.
//
export class Account {
  //
  // The name the ledger knows the account by.
  //
  name

  //
  // The balance in cents.
  //
  balance = 0n

  //
  // How far below zero the balance may go, in cents.
  //
  overdraftLimit

  //
  // Every change to the balance, oldest first: entries of description and amount in cents.
  //
  entries = []

  //
  // Creates an account with a zero balance.
  //
  constructor(name, overdraftLimit = 0n) {
    this.name = name
    this.overdraftLimit = overdraftLimit
  }

  //
  // Returns whether the account can pay the amount without going past its overdraft limit.
  //
  canPay(cents) {
    return this.balance - cents >= -this.overdraftLimit
  }

  //
  // Changes the balance by the amount and records the entry.
  //
  post(description, cents) {
    this.balance += cents
    this.entries.push({
      description,
      cents,
    })
  }
}
