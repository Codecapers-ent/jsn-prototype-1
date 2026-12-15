console.log("slow starts")
export const value = await new Promise(resolve => setTimeout(() => resolve("settled"), 10))
console.log("slow ends")
