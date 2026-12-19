// QuotaExceededError: a DOMException with quota and requested, the checks of its options, and
// the error sessionStorage throws when an item would pass the quota.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

console.log(typeof QuotaExceededError, QuotaExceededError.length, Object.getPrototypeOf(QuotaExceededError) === DOMException);
const plain = new QuotaExceededError();
console.log(plain.name, plain.message, plain.code, plain.quota, plain.requested, plain instanceof DOMException);
const sized = new QuotaExceededError("full", { quota: 10, requested: 12 });
console.log(sized.message, sized.quota, sized.requested, Object.prototype.toString.call(sized));
attempt(() => new QuotaExceededError("x", { quota: -1 }));
attempt(() => new QuotaExceededError("x", { quota: 5, requested: 2 }));
attempt(() => new QuotaExceededError("x", { quota: NaN }));
attempt(() => QuotaExceededError.prototype.quota);
attempt(() => sessionStorage.setItem("big", "x".repeat(6 * 1024 * 1024)));
console.log(sessionStorage.length);
