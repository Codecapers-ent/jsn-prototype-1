//
// A WeakRef's target stays alive until the job that made the WeakRef or read it ends, however much
// memory the job uses after that, so deref() gives the same answer all through a job.
//

function churn() {
  let text = ""
  for (let index = 0; index < 200000; index++) {
    text = { index, previous: [index, String(index)] }
  }
  return text.index
}

function make() {
  return new WeakRef({ name: "kept" })
}

const made = make()
churn()
console.log(made.deref().name)
churn()
console.log(made.deref().name)

const refs = []
for (let index = 0; index < 100; index++) {
  refs.push(new WeakRef({ index }))
}
churn()
console.log(refs.every((ref, index) => ref.deref()?.index === index))

queueMicrotask(() => {
  const ref = make()
  churn()
  console.log(ref.deref().name)
})
