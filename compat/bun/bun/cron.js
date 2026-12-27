// Behaviour: Bun.cron.parse, the next time of a schedule
//
// Works out when each schedule next runs after a fixed date.
//

const from = new Date("2026-01-15T10:30:00Z")
for (const schedule of ["* * * * *", "0 0 * * *", "@weekly", "*/15 9-17 * * 1-5", "0 0 29 2 *",
  "0 12 * * SUN"]) {
  console.log(schedule, Bun.cron.parse(schedule, from, { tz: "UTC" })?.toISOString())
}
try {
  Bun.cron.parse("60 * * * *")
} catch (error) {
  console.log(error.constructor.name)
}
const job = Bun.cron("0 0 1 1 *", () => {})
console.log(job.cron)
job.stop()
