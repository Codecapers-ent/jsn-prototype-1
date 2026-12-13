//
// Builds the customer record the program sends through JSON, with values of every type the codec
// handles.
//

//
// Returns a new customer record, so each caller can change its copy.
//
export function sampleCustomer() {
  return {
    customerId: 1042,
    fullName: "Ada Lovelace",
    email: "ada@example.com",
    password: "correct horse",
    joinedAt: new Date(Date.UTC(2025, 11, 31, 23, 59, 58)),
    lifetimeCents: 123456789012345678901234567890n,
    tags: new Set(["vip", "newsletter"]),
    preferences: new Map([
      ["theme", "dark"],
      ["language", "en"],
    ]),
    orders: [
      {
        orderId: "A-1",
        totalCents: 2599n,
        items: ["book", "pen"],
        shippedAt: null,
      },
      {
        orderId: "A-2",
        totalCents: 100n,
        items: [],
        shippedAt: new Date(Date.UTC(2026, 0, 2, 3, 4, 5, 6)),
      },
    ],
    notes: "line one\nline \"two\"\ttabbed   separator",
  }
}
