// A module whose exports, top-level bindings and namespace object hold values for
// holds-values.js, which imports it, so a module's own bindings are tested as holders too. Run on
// its own, it prints nothing, as node does.
const fresh = (label) => ({ label, list: [label, { deeper: `${label}!` }] });

export const exported = fresh("module export");
export let changed = null;
export function change() { changed = fresh("module live binding"); }
const hidden = fresh("module binding");
export const readHidden = () => hidden;
export default fresh("module default");
