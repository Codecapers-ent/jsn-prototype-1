//
// node:internal/util/colors, the colors node's built-in modules put in their messages, such as
// util.diff's and node:assert's. Node fills them in when standard error is a terminal that shows
// colors; jsn cannot tell that yet, so they stay empty and its messages have no colors.
// docs/node-modules.md explains how built-in modules work.
//

const colors = {
  blue: "",
  green: "",
  white: "",
  yellow: "",
  red: "",
  gray: "",
  clear: "",
  reset: "",
  hasColors: false,
  shouldColorize(stream) {
    return false;
  },
  refresh() {},
};

export default colors;
