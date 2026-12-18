//
// Private fields, methods and accessors belong to the class that declares them and no list of an
// object's own keys shows them: Reflect.ownKeys, Object.getOwnPropertySymbols,
// Object.getOwnPropertyNames and Object.getOwnPropertyDescriptors see only the public members.
//

const marker = Symbol("marker");

class Account {
    #balance = 10;
    static #count = 0;
    owner = "sam";
    [marker] = true;

    #audit() {
        return this.#balance;
    }

    get #doubled() {
        return this.#balance * 2;
    }

    constructor() {
        Account.#count += 1;
    }

    report() {
        return [this.#audit(), this.#doubled, Account.#count];
    }
}

const account = new Account();
console.log(Reflect.ownKeys(account));
console.log(Object.getOwnPropertySymbols(account));
console.log(Object.getOwnPropertyNames(account));
console.log(Object.keys(Object.getOwnPropertyDescriptors(account)));
console.log(Reflect.ownKeys(Account).filter(key => typeof key === "symbol"));
console.log(account.report());
console.log({ ...account });
