// A var in a catch block cannot redeclare a name bound by a catch pattern.
try {} catch ([e]) { var e }
