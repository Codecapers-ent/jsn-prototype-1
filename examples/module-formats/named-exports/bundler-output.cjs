//
// Names its exports in code that never runs, as a bundler does for a module whose exports node could
// not find otherwise.
//
const made = {};
made["hinted"] = "hinted";
module.exports = made;
0 && (module.exports = { hinted });
