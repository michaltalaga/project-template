# Shared memory

Lasting decisions and hard-won facts about this template repository, one line each. Generic notes that every project needs go in `template/docs/memory.md.jinja` instead.

## Decisions

- The repository's name has no "copier" or "base" in it, by design.
- Projects call the shared workflows at `@main`, not at a tag, so a fix reaches every project at once without a `copier update`.
- The formatter is dprint, not Prettier: Prettier always breaks lines at a fixed width and drops the author's breaks everywhere but in objects; dprint keeps them and adds none (checked 2026-12).
