// node:v8's heap statistics: getHeapStatistics, getHeapSpaceStatistics, getHeapCodeStatistics
// and getCppHeapStatistics give objects with node's keys in node's order. The figures depend
// on the engine and on the moment, so the example prints the keys, the types and how the
// figures relate, which hold for V8's heap in node and for jsn's own heap.
import v8, {
  getCppHeapStatistics,
  getHeapCodeStatistics,
  getHeapSpaceStatistics,
  getHeapStatistics,
} from "node:v8";

const statistics = getHeapStatistics();
console.log(Object.keys(statistics));
console.log(Object.values(statistics).every((value) => typeof value === "number" && Number.isInteger(value) && value >= 0));
console.log(statistics.used_heap_size > 0, statistics.used_heap_size <= statistics.total_heap_size);
console.log(statistics.heap_size_limit >= statistics.total_heap_size, statistics.does_zap_garbage, statistics.number_of_detached_contexts);
console.log(statistics.number_of_native_contexts >= 1, statistics.peak_malloced_memory >= 0);

// Allocating raises the bytes allocated since the program started.
const before = getHeapStatistics().total_allocated_bytes;
const kept = Array.from({ length: 10000 }, (_, index) => ({ index }));
console.log(getHeapStatistics().total_allocated_bytes > before, kept.length);

const spaces = getHeapSpaceStatistics();
console.log(Array.isArray(spaces), spaces.length > 0);
console.log(spaces.every((space) => Object.keys(space).join() === "space_name,space_size,space_used_size,space_available_size,physical_space_size"));
console.log(spaces.every((space) => typeof space.space_name === "string" && space.space_name.endsWith("_space")));
console.log(spaces.some((space) => space.space_name === "old_space"), spaces.some((space) => space.space_name === "large_object_space"));
console.log(spaces.every((space) => space.space_used_size <= space.space_size));

const code = getHeapCodeStatistics();
console.log(Object.keys(code), Object.values(code).every((value) => Number.isInteger(value) && value >= 0));

const brief = getCppHeapStatistics("brief");
console.log(Object.getPrototypeOf(brief), Object.keys(brief), brief.detail_level, brief.space_statistics, brief.type_names);
const detailed = getCppHeapStatistics();
console.log(detailed.detail_level, Array.isArray(detailed.space_statistics), detailed.used_size_bytes <= detailed.committed_size_bytes);
try {
  getCppHeapStatistics("full");
} catch (error) {
  console.log(error.name, error.code, error.message);
}
console.log(v8.getHeapStatistics === getHeapStatistics, v8.getCppHeapStatistics.length);
