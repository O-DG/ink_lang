## Summary

<!-- One or two sentences: what this pull request does. -->

## Motivation

<!-- Why: the bug, trial finding or design reason. Link the issue (Fixes #123). -->

## Changes

<!-- The changes a reviewer should know about, grouped by area
     (language, library, compiler, runtime, tools, docs). -->

## Compatibility

<!-- Can an existing program change meaning or stop compiling? If yes, say how,
     and add it under "Compatibility notes" in CHANGELOG.md. Otherwise: "None." -->

## Verification

<!-- The commands you ran and their results (exit status, test counts). -->

- [ ] `./build.sh` reproduces itself; `bootstrap/ink.c` refreshed if the compiler, prelude or runtime changed
- [ ] `sh tests/run.sh` passes
- [ ] New or changed behaviour has a test in `tests/cases` or `tests/errors`
- [ ] `docs/SPEC.md` / `docs/GUIDE.md` updated for language changes; embedded copies regenerated
- [ ] `CHANGELOG.md` updated under `Unreleased`
