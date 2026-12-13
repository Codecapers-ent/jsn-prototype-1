//
// Exports a let binding and its own default as a live binding through an export list, so the
// default changes too when the module assigns the variable.
//

//
// The current theme name.
//
let theme = "light"

export { theme, theme as default }

//
// Changes the theme.
//
export function setTheme(name) {
  theme = name
}
