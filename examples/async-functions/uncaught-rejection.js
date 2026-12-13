//
// Lets a rejection pass up through three levels of async functions and leaves the promise of the
// top call without a handler. The program prints what ran before, then ends with exit code 1 as
// soon as the microtasks run out, so the timer it set never fires.
//

//
// Checks the order total, and throws after a wait when it is below zero.
//
async function checkTotal(total) {
  await null
  console.log("checking the total")
  if (total < 0) {
    throw new RangeError("the total is below zero")
  }
  return total
}

//
// Builds an invoice after checking its total.
//
async function buildInvoice(lines) {
  console.log("building the invoice")
  const total = await checkTotal(lines.reduce((sum, line) => sum + line, 0))
  return `invoice for ${total}`
}

//
// Sends the invoice, with a finally that runs on the way up.
//
async function sendInvoice(lines) {
  try {
    const invoice = await buildInvoice(lines)
    console.log(`sending ${invoice}`)
  } finally {
    console.log("sendInvoice finally")
  }
}

setTimeout(() => {
  console.log("this timer never fires")
}, 1000)

sendInvoice([10, 20]).then(() => {
  console.log("the first invoice was sent")
  sendInvoice([5, -50])
  console.log("the second invoice is left without a handler")
})
