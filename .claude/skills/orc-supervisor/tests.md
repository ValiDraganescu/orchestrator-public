# Writing tests

Only when `project.md` → Gate lets the project have tests. A project whose profile says it has none gets none, and this file doesn't apply.

For each slice, before you write any test, in this order:

1. **List the happy paths**: what the slice lets someone do when everything goes right, one line each, with the input and the result they rely on.
2. **List the error paths**: what happens when something goes wrong in a way the slice handles (invalid input, a refused permission, a service that fails, a missing record), one line each, with the result the user or caller should see.
3. **List the edge cases**: the boundaries and odd inputs (empty, one, many, the limit and one past it, duplicates, concurrent calls, time zones, very long text, unusual characters), one line each, with the expected result.
4. **Write the tests for the happy paths and the error paths**, one test per line of those two lists, in the project's framework, beside the code the way the project does it. Run them as `project.md` → Gate says.
5. **Save the edge cases** in `<docs>/features/<feature>/edge-cases.md`. Don't write their tests.

## edge-cases.md

One `## <slice>` section per slice, and under it one line per edge case:

```
- [ ] <the case>: <input or situation> → <expected result> (`<file or function it concerns>`)
```

Write the edge-case tests only when the user asks, for the cases they name, or for all of them when they say so. Tick each line (`- [x]`) once its test exists and passes, and name the test file after the line.

It shows as the feature's Edge cases tab in the Features tool window. When you report a slice, and when the feature is ready to merge, say how many cases wait in it.
