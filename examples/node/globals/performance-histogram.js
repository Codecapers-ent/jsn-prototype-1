// node:perf_hooks' createHistogram: recorded values, their statistics, percentiles, JSON
// and moving averages, adding, subtracting and resetting, and the errors node gives.
import { createHistogram } from "node:perf_hooks";
import util from "node:util";

const empty = createHistogram();
console.log(util.inspect(empty));
console.log(empty.minBigInt, empty.maxBigInt, empty.countBigInt, empty.exceedsBigInt);

const histogram = createHistogram();
for (const value of [1, 2, 3, 1000, 2047, 2048, 2049, 123456, 1e12]) {
    histogram.record(value);
}
histogram.record(5n);
console.log(util.inspect(histogram));
console.log(JSON.stringify(histogram));
console.log(histogram.count, histogram.min, histogram.max, histogram.mean, histogram.stddev);
console.log(histogram.skewness, histogram.kurtosis, histogram.countAt(2049));
console.log(histogram.cdf(2048), histogram.ccdf(2048), histogram.cdf(0), histogram.cdf(1e15));
console.log(histogram.percentile(50), histogram.percentile(99.9), histogram.percentileBigInt(100));
console.log(histogram.percentilesBigInt);
console.log(histogram instanceof histogram.constructor, Object.keys(histogram));
console.log(Object.getOwnPropertyNames(Object.getPrototypeOf(histogram)));

const limited = createHistogram({ lowest: 1, highest: 100, figures: 2, halfLife: 2, threshold: 10 });
for (const value of [5, 50, 101, 200n, 7, 99]) {
    limited.record(value);
}
console.log(limited.toJSON());

const corrected = createHistogram();
corrected.recordCorrected(10, 3);
corrected.recordCorrected(100n, 30n);
console.log(corrected.count, [...corrected.percentiles]);
corrected.add(histogram);
console.log(corrected.count, corrected.exceeds, corrected.max);
corrected.subtract(histogram);
console.log(corrected.count, corrected.resetCount, corrected.max);
corrected.reset();
console.log(corrected.count, corrected.resetCount, corrected.mean);

const delta = createHistogram();
delta.recordDelta();
delta.recordDelta();
console.log(delta.count, delta.min >= 0);

const attempts = [
    () => histogram.record(-1),
    () => histogram.record(1.5),
    () => histogram.record(-1n),
    () => histogram.record(2n ** 64n),
    () => histogram.record("1"),
    () => histogram.percentile(0),
    () => histogram.percentile(101),
    () => histogram.cdf("x"),
    () => histogram.recordCorrected(1n, 1),
    () => histogram.recordCorrected(5, 0),
    () => histogram.add({}),
    () => histogram.subtract(null),
    () => createHistogram(null),
    () => createHistogram({ lowest: 0 }),
    () => createHistogram({ lowest: 0n }),
    () => createHistogram({ lowest: 10, highest: 15 }),
    () => createHistogram({ lowest: 10n, highest: 15n }),
    () => createHistogram({ figures: 6 }),
    () => createHistogram({ halfLife: -1 }),
    () => createHistogram({ threshold: "1" }),
    () => createHistogram({ lowest: 2n ** 60n, highest: 2n ** 63n - 1n, figures: 5 }),
    () => Object.getOwnPropertyDescriptor(Object.getPrototypeOf(Object.getPrototypeOf(histogram)), "count").get.call({}),
    () => histogram.record.call({}, 1),
    () => new histogram.constructor(),
];
for (const attempt of attempts) {
    try {
        attempt();
        console.log("no error");
    } catch (error) {
        console.log(`${error.name} ${error.code}: ${error.message}`);
    }
}
