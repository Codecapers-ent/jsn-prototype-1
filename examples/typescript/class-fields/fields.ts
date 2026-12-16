//
// Uses types on class fields, which jsn erases: a field with a type annotation, with and without
// an initializer, static and private fields, optional fields with `?`, and a field that a `!`
// says is set before it is read.
//

class Account {
    owner: string;
    balance: number = 0;
    notes?: string[];
    opened!: string;
    #secret: number = 1234;
    static count: number = 0;
    static kinds: { saving: string; current: string } = {
        saving: "saving",
        current: "current",
    };

    constructor(owner: string) {
        this.owner = owner;
        this.open("today");
        Account.count += 1;
    }

    open(when: string): void {
        this.opened = when;
    }

    describe?: () => string;

    check(secret: number): boolean {
        return secret === this.#secret;
    }
}

const account: Account = new Account("sam");
account.balance += 25;
console.log(account.owner, account.balance, account.opened, account.notes);
console.log(account.check(1234), account.check(1), Account.count);
console.log(Account.kinds.saving, typeof account.describe);
console.log(Object.keys(account).join(","));
console.log(new Account("kim").describe === undefined, Account.count);
