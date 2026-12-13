//
// Defines async functions in every form the language has: declarations, expressions, arrow
// functions with and without braces, object methods, class methods, static and private methods,
// methods that use this and super, and an arrow function that reads the this of its method.
//

//
// Waits the delay in milliseconds, so every async form below has a real await.
//
function sleep(milliseconds) {
  return new Promise((resolve) => {
    setTimeout(resolve, milliseconds)
  })
}

//
// Doubles a number after a wait.
//
async function doubleLater(value) {
  await sleep(1)
  return value * 2
}

const tripleLater = async function triple(value) {
  await sleep(1)
  return value * 3
}

const addLater = async (left, right) => {
  await sleep(1)
  return left + right
}

const negateLater = async (value) => -(await doubleLater(value)) / 2

const calculator = {
  base: 100,
  async addToBase(value) {
    await sleep(1)
    return this.base + value
  },
  async ["computed" + "Name"]() {
    return "a method with a computed name"
  },
}

//
// Keeps a running total that async methods change, to show that this is the instance across
// awaits.
//
class Account {
  //
  // The balance in whole units.
  //
  #balance = 0

  //
  // Adds the amount after a wait and returns the new balance.
  //
  async deposit(amount) {
    await sleep(1)
    this.#balance += amount
    return this.#balance
  }

  //
  // Adds every amount in turn through the private method, with an arrow function that reads this
  // from the method around it.
  //
  async depositAll(amounts) {
    const depositOne = async (amount) => this.#depositQuietly(amount)
    for (const amount of amounts) {
      await depositOne(amount)
    }
    return this.#balance
  }

  //
  // Adds the amount after a wait without returning anything.
  //
  async #depositQuietly(amount) {
    await sleep(1)
    this.#balance += amount
  }

  //
  // Opens an account with a first deposit.
  //
  static async open(amount) {
    const account = new Account()
    await account.deposit(amount)
    return account
  }
}

//
// Adds interest to every deposit, calling the deposit method of Account through super after a
// wait of its own.
//
class SavingsAccount extends Account {
  //
  // Deposits the amount with ten percent added.
  //
  async deposit(amount) {
    await sleep(1)
    return super.deposit(amount + amount / 10)
  }
}

//
// Calls each form and prints what it returned.
//
async function main() {
  console.log(`declaration: ${await doubleLater(21)}`)
  console.log(`expression: ${await tripleLater(5)}`)
  console.log(`arrow function: ${await addLater(2, 3)}`)
  console.log(`arrow function without braces: ${await negateLater(8)}`)
  console.log(`object method: ${await calculator.addToBase(23)}`)
  console.log(`computed method: ${await calculator.computedName()}`)
  const account = await Account.open(10)
  console.log(`static method then deposit: ${await account.deposit(5)}`)
  console.log(`private method in a loop: ${await account.depositAll([1, 2, 3])}`)
  const savings = new SavingsAccount()
  console.log(`subclass method calling super: ${await savings.deposit(50)}`)
  console.log(`each async function is an ${doubleLater.constructor.name}`)
  console.log(`an async arrow function has no prototype: ${addLater.prototype === undefined}`)
  console.log(`async methods have the names ${calculator.addToBase.name} and ${Account.open.name}`)
}

main()
