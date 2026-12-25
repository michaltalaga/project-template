# Shared memory

Lasting decisions and hard-won facts about this template repository, one line each. Generic notes that every project needs go in `template/docs/memory.md.jinja` instead.

## Decisions

- The repository's name has no "copier" or "base" in it, by design.
- Projects call the shared workflows at `@main`, not at a tag, so a fix reaches every project at once without a `copier update`.
- The formatter is dprint, not Prettier: Prettier always breaks lines at a fixed width and drops the author's breaks everywhere but in objects; dprint keeps them and adds none (checked 2026-12).
- Workflows hand work on by events (`repository_dispatch`, `.github/actions/announce`), not by `workflow_run` or by starting another workflow by name (Michal, 2026-12-17): GitHub starts no workflow for a push made with a run's own token, and no `workflow_run` after a run that token started, so a fix never went live; a workflow that names another was rejected, and a GitHub App's key to push with was rejected as a hack.
- A newer commit on `main` cancels the CI run of an older one (Michal, 2026-12-24), so only the newest is tested and announced: pushes that keep coming closer together than one CI run takes hold back `main-passed`, and with it a deploy, until they pause. In 178 runs of one busy project that would have cancelled 42 and held the result back 29 minutes at worst. `cancel-in-progress: false` would end that wait, but finish outdated runs.
- Fix CI ends once a newer commit on `main` is tested (2026-12-24): it used to work on, for up to 42 minutes, on failures that a newer commit had already fixed, and pushed second fixes for the same thing. A session whose own push broke `main` cancels Fix CI's run and fixes it itself (the rule in `CLAUDE.md`).
- A project gets the template's later changes to its files only when someone runs `node scripts/update-templates.ts` there; no workflow does it (Michal, 2026-12-17).
- Updating comes from the top (Michal, 2026-12-17): project-template renders `scripts/update-templates.ts`, which updates every template a project is made from, found by its `.copier-answers*.yml`, so a layer brings no update setup of its own; before it, an agent working in a project didn't find the templates it came from. Only the shared workflows, called at `@main`, reach it by themselves, so a project with its own CI gets the callers of the shared fixers from the template too.
- The app's dprint is 0.66.3: 0.67.1's package for Intel Macs was pulled from npm, and the npm of Node 26 then refuses in `npm ci` a lock file written for 0.67.1, even on Linux; 0.67.2 has every build (checked 2026-12-24).
- The docs cleanup takes no project-specific instructions as an input: a project's `CLAUDE.md` and `.claude/rules/` say what its docs hold, where they live and how they are kept, and the cleanup follows them over its own steps.
- Issues that Fix CI opens close themselves once their check passes again, and a failure that returns reopens its issue (Michal, 2026-12-25): one project had gathered 12, eight of them about one test, all fixed long before.
- No workflow deletes old branches (Michal, 2026-12-25, after a weekly one was put to him twice): sessions shouldn't leave any in the first place, and he removes the rare one by hand.
