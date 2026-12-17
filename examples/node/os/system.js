//
// The processor, memory and clock readings of node:os, printed as what stays the same on every
// system: key orders, types and relations between the readings. No reading itself is printed,
// because each one belongs to the machine the program runs on.
//

import os from "node:os"

const cpus = os.cpus()
console.log(Array.isArray(cpus), cpus.length > 0)
console.log(cpus.every(cpu => Object.keys(cpu).join(",") === "model,speed,times"))
console.log(cpus.every(cpu => typeof cpu.model === "string" && cpu.model.length > 0))
console.log(cpus.every(cpu => typeof cpu.speed === "number" && cpu.speed >= 0))
console.log(cpus.every(cpu => Object.keys(cpu.times).join(",") === "user,nice,sys,idle,irq"))
console.log(cpus.every(cpu => Object.values(cpu.times).every(time => Number.isInteger(time) && time >= 0)))
console.log(cpus.every(cpu => Object.getPrototypeOf(cpu) === Object.prototype && Object.getPrototypeOf(cpu.times) === Object.prototype))

const load = os.loadavg()
console.log(Array.isArray(load), load.length, load.every(value => typeof value === "number" && value >= 0 && Number.isFinite(value)))
console.log(os.platform() !== "win32" || load.every(value => value === 0))

console.log(Number.isInteger(os.totalmem()), os.totalmem() > 0)
console.log(Number.isInteger(os.freemem()), os.freemem() >= 0, os.freemem() <= os.totalmem())

const firstUptime = os.uptime()
console.log(typeof firstUptime, firstUptime > 0, os.uptime() >= firstUptime)

const parallelism = os.availableParallelism()
console.log(Number.isInteger(parallelism), parallelism >= 1, parallelism <= cpus.length)
