# Compatibility checks

Programs that the compatibility checks run to measure how much of a complete JavaScript and Node.js implementation jsn gives. They are not examples: no smoke test runs them, and a check that fails never fails CI. [scripts/check-compat-esm.sh](../scripts/check-compat-esm.md) runs the checks in `esm/`, and the [Test Compiler workflow](../docs/workflows/test-compiler.md) shows the result as a checklist on the run page.

## Layout

```
compat/
├── package.json           Sets "type": "module", so node runs every check as an ES module.
└── esm/
    └── <check>/           One folder per ES module check, such as live-bindings.
        ├── main.js        The entry module. Its first line, a // comment, names the check.
        └── <module>.js    The modules it imports.
```

## Writing a check

A check is checked against node live, as an example is: node v24 runs `main.js` from the check's folder, jsn compiles it and the executable runs from the same folder, and the check passes when the two write the same standard output and end with the same exit code. So a check prints the same output on every run and every platform, prints an error's constructor name rather than its message, and prints only the end of a path or URL. Its first line names the check as the checklist shows it, such as `// Live bindings`.
