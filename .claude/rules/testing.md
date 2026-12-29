# Testing

Every change to `lib/` is made with test-driven development. Take one behavior at a time:

1. **Red.** Write one test for it, and run only that test. It has to fail because the behavior is missing, not because
   of a typo or a wrong setup. If it passes already, find out why: the test may prove nothing, or the behavior may
   already exist.
2. **Green.** Write the least code that makes it pass, and run the test file.
3. **Refactor.** Clean up the code and the test while everything passes, without adding behavior.

Then take the next one. Do not write all the tests first and then all the code.

## Rules

- No code in `lib/` without a failing test that asks for it. To fix a bug, first reproduce it in a test.
- A pure refactoring needs no new failing test, but the tests must cover the code before you change it.
- Test what a caller can observe, not private methods or instance variables.
- Never weaken, skip or delete a test to make it pass. If a behavior changes on purpose, change its test first, as the
  red step.
- For threads and timeouts, wait for a condition with a limit, rather than sleeping for a fixed time.
- Tests use test-unit and WebMock, and never reach the network. A lambda is enough to stand in for a model.
