# AGENTS.md

`CLAUDE.md` is a symlink to this file.

1. **The main agent plans.** It reads the code, resolves open questions with the user and writes a concrete plan. It doesn't write code, but it
   edits everything else itself: docs, agent instructions and the root tooling (`Rakefile`, `Gemfile`,
   `smart_graph.gemspec`).
2. **It hands the plan off to the subagent that owns the code**, which implements it using TDD: a failing test first, then the code that makes it pass.
   - `implementer`: `lib/` and `test/` only.
3. **The main agent reviews** the diff, runs `bundle exec rake`, and owns commits and pushes.
