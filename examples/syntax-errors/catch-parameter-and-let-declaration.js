// A let in a catch block cannot redeclare the catch parameter.
try {} catch (e) { let e }
