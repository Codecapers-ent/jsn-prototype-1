# write-test-overview.sh

Writes the overview of one test suite as Markdown, so a reader sees the results at a glance in a local run, in the job log and on the GitHub Actions run page. The test scripts call it once they have the result of each test.

```sh
scripts/write-test-overview.sh "Unit tests" "Every function in src/." tmp/unit-tests/unit-tests.results
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<title>` | Yes | The heading of the overview, the name of the suite. |
| `<description>` | Yes | One line saying what the suite covers. |
| `<results-file>` | Yes | The result of each test, one per line: `PASS` or `FAIL`, a tab, the category, a tab and the name of the test. An empty category puts the test straight under "All tests". |

It prints the heading, the description and one collapsible line, "✅ All tests (N passed)" or "❌ All tests (N failed, M passed)", which opens to one line per test. Tests with a category are grouped in a collapsible line per category, in the order the categories first appear. Any block with a failure in it starts open, so failures show without a click. When `$GITHUB_STEP_SUMMARY` is set, it also appends the overview to that file, which GitHub Actions shows on the run page.
