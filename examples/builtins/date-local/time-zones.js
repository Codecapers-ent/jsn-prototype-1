//
// Local time follows the machine's time zone, which TZ names, and changing process.env.TZ
// changes it. Date, Intl.DateTimeFormat and Temporal all use the same zone when a program gives
// none.
//

const january = new Date(Date.UTC(2026, 0, 1))
const july = new Date(Date.UTC(2026, 6, 1, 12, 30))
const early = new Date(Date.UTC(1850, 5, 1))
const late = new Date(Date.UTC(2090, 5, 1))

const zones = [
  "Australia/Brisbane",
  "Australia/Sydney",
  "Australia/Lord_Howe",
  "America/New_York",
  "America/Sao_Paulo",
  "America/St_Johns",
  "Antarctica/Troll",
  "Europe/London",
  "Europe/Dublin",
  "Africa/Casablanca",
  "Asia/Kolkata",
  "Asia/Kathmandu",
  "Pacific/Apia",
  "Indian/Reunion",
  "Etc/GMT+3",
  "GMT",
  "Etc/GMT",
  "UTC",
]

for (const zone of zones) {
  process.env.TZ = zone
  console.log(zone, january.getTimezoneOffset(), july.getTimezoneOffset(), early.getTimezoneOffset())
  console.log(" ", january.toString())
  console.log(" ", july.toString())
  console.log(" ", early.toString())
  console.log(" ", late.toString())
  console.log(" ", july.toLocaleString("en-US"), "|", july.toLocaleTimeString("en-US", { timeZoneName: "long" }))
  const format = new Intl.DateTimeFormat("en-US", { dateStyle: "full", timeStyle: "full" })
  console.log(" ", format.resolvedOptions().timeZone, "|", format.format(january))
  console.log(" ", format.formatRange(january, july))
  console.log(" ", Temporal.Now.timeZoneId(), Temporal.Now.zonedDateTimeISO().timeZoneId)
  console.log(" ", Temporal.Instant.from("2026-07-01T12:30Z").toLocaleString("en-US"))
}

//
// A format keeps the zone it was made in.
//
process.env.TZ = "Europe/Paris"
const paris = new Intl.DateTimeFormat("en-US", { timeStyle: "short" })
process.env.TZ = "Asia/Tokyo"
console.log(paris.format(july), new Intl.DateTimeFormat("en-US", { timeStyle: "short" }).format(july))

//
// A local time the clocks skip takes the offset from before the change, and one that comes twice
// is the first of the two.
//
for (const [zone, month, day, hour] of [
  ["America/New_York", 2, 8, 2],
  ["America/New_York", 10, 1, 1],
  ["Australia/Sydney", 9, 4, 2],
  ["Australia/Sydney", 3, 5, 2],
  ["Europe/London", 2, 29, 1],
  ["Europe/London", 9, 25, 1],
]) {
  process.env.TZ = zone
  const date = new Date(2026, month, day, hour, 30)
  console.log(zone, date.toISOString(), date.getHours(), Date.parse(`2026-${String(month + 1).padStart(2, "0")}-${String(day).padStart(2, "0")}T0${hour}:30`) === date.getTime())
}
