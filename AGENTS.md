# AGENTS.md

`Bonnie.jl` is a library of support code for embedding interactive, server-side
[Bonito.jl](https://github.com/SimonDanisch/Bonito.jl) apps in web applications
built on [HTTP.jl](https://github.com/JuliaWeb/HTTP.jl) (2.x series).

## Style — DRY and reuse first

Follow the patterns already in the codebase rather than inventing new ones.
Be succinct!

## Documentation

Much of `docs/` and `README.md` is written with LLM assistance. Sections that
are entirely or almost entirely LLM generated are marked with a robot emoji
(🤖) — see the "Some docs are machine-generated" note on the docs front page
(`docs/src/index.md`). `docs/src/internals.md` is currently marked as
machine-generated.

## Workflow

Work in a git worktree per task, never directly on `main`:

```sh
git worktree add ../Bonnie.jl-<task> -b <task>
```

Commit there, but never add 'Co-Authored By: Claude' or similar to the commit, push with `git push -u origin <task>`, and open a pull request with `gh pr create`. Clean up with `git worktree remove` after merge.
