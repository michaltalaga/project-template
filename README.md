# project-template

The working rules, Claude Code hooks and GitHub workflows that every project of Michal's shares, as a [Copier](https://copier.readthedocs.io) template. It holds only what is generic; anything tied to one project or one platform lives in that project or in a template layered on top.

## Use

```sh
uvx copier copy gh:michaltalaga/project-template my-project   # new project
node scripts/update-templates.ts                              # in a project: pull in the changes of every template it is made from
```

Copier asks for the project's name, the owner's name, the app's folder (`.` when the app is the repository's root), whether the project runs its own CI (and then the command that checks everything), whether CI tests work before it is in `main`, and the Node version, and keeps the answers in the project's `.copier-answers.yml`. An existing project adopts the template the same way: `uvx copier copy` in its folder, keeping its own version of each file it has changed. The project's README lists the one-time GitHub setup.

## What a project gets

- Rules for Claude in `CLAUDE.md`: how we work, clean code, TypeScript only, the provider model, hooks, tests and docs.
- Shared memory in `docs/memory.md`, and a Claude Code hook that blocks Claude's machine-local memory so notes land there.
- A Claude Code hook that formats (dprint, with no line length limit) and lint-fixes (oxlint) every file Claude edits in the app, and a pre-commit hook that does the same.
- CI that runs the full check on every push to `main`, except one that changes only Markdown outside the app. An app whose check is slow splits it into `ci:<part>` scripts, which run on several machines at once. A newer push cancels the run of an older one. When it fails, Claude tries once to fix `main`, until a newer commit is tested, and opens an issue when it can't, which closes once CI passes again.
- If it asks for it, work tested before it is in `main`: whoever has some pushes it to a branch `to-main/<topic>`, which CI tests, merges into `main` once it passes, and deletes. One that conflicts with `main` fails at once, before the tests; notes that both added to `docs/memory.md` are joined and are no conflict (`.github/actions/join-notes`). Branches are tested side by side; what is merged with newer work is checked joined with it first (its types, and the app's script `test:joined`, if it has one, for its quick tests), and tested again on `main`. Claude fixes a branch that fails, or conflicts with `main`, as it does `main`, and a git hook refuses Claude's own pushes to `main`.
- Workflows that hand work on by events (below), so none of them names another.
- Dependabot, for versions at least a week old, whose PRs merge when the check passes. When it fails, Claude fixes the update, and the workflow, not Claude, tests the fix and merges it; what isn't merged is told of, in a comment on the PR. Where work is tested before it is in `main`, a failing update goes the way of all other work instead: Fix CI fixes its branch or opens an issue, and `into-main.yml` tests and merges it.
- A weekly docs cleanup by Claude, which cuts each doc down to what the code can't say, as one PR for the owner to review.

## How changes reach projects

- **Workflows.** A project's workflows only call the shared workflows in `.github/workflows/` here, at `@main`. A change here reaches every project at once, so a shared workflow must stay compatible with the callers projects already have.
- **Everything else** is copied into the project, and Copier merges later changes into it when someone runs `node scripts/update-templates.ts` there. The script comes from here, so every project has it: it runs `uvx copier update` for each template the project is made from, this one first, then each layer, committing each on its own, and stops at a conflict for a person to resolve. The project's `README.md` and the app's `package.json` belong to the project after the first copy, and updates leave them alone.

## Events

GitHub starts no workflow for what a run does with its own token, such as a push to `main` or `live`, but it always starts the workflows that listen for a `repository_dispatch` event. So a workflow that did something announces it with the shared action `.github/actions/announce`, and any workflow that should follow listens for that event. Neither knows the other, and no key beyond the run's own is needed.

| Event | Announced by | Means |
| --- | --- | --- |
| `main-changed` | a workflow that pushed or merged into `main` (the fixers, the Dependabot merge) | CI should test `main`. CI listens for it as well as for pushes. |
| `main-passed`, `main-failed` | CI's last job, on `main`; `main-failed` also by any other check of `main` that fails, such as a nightly one | The result, with the commit and the run. Fix CI listens for `main-failed`; a template layered on top may listen for `main-passed`, such as to deploy. |
| `branch-changed` | a workflow that pushed to a branch `to-main/<topic>`, or to one of Dependabot's (the CI fixer) | It should be tested and merged. `into-main.yml` listens for it as well as for pushes. |
| `branch-merged`, `branch-failed` | `into-main.yml`; `branch-failed` also by the Dependabot check | What became of such a branch, with its name. Fix CI listens for `branch-failed`. A merge is also announced as `main-passed` when `main` is now the very commit that passed, or as `main-changed` when it was merged with newer work. |
| `live-moved` | whatever moves a branch `live` forward | The commit now live, for workflows that follow a deploy, such as a release. |

An event starts the workflow as `main` holds it, so a listener takes the commit from the event, not from the run. GitHub names such a run after the event, which says little in the Actions list (a finished fix showed as `main-failed` with a green tick), so the event also carries the commit's title, and a listener sets a `run-name` that says what it does. Only those who may push to the repository can send one.

An event also puts a run of each listener in the Actions list, so Fix CI listens only for failures: started by every pass too, it seemed to be at work all day while nothing failed. What a pass leaves to do, the run that passed does itself, in its job "Clean up after failures": that job is in Fix CI's concurrency group, so it ends a fix still under way, and closes the issues about that check with the shared action `.github/actions/close-issues`. Any other check of `main` whose failures are announced, such as a nightly one, needs such a job too.

## A project with its own CI

A project whose own CI checks pull requests, rather than one Node app with `npm run check`, answers yes to Copier's question about its own CI, and gives the command that checks everything and any more tools Claude needs to run it, such as `Bash(dotnet:*)`. It then gets no `ci.yml`, Dependabot check, Dependabot fixer or `.github/dependabot.yml` from here, and keeps its own. It still gets, with its answers:

- `fix-ci.yml`, the CI fixer, as every project does;
- `dependabot.yml`, which calls `dependabot-after-ci.yml` each time its CI ends, in place of the Dependabot check: a Dependabot PR merges once that CI passed on it, and a failing one goes to Claude through `fix-dependabot.yml`; the merge is then announced as `main-changed`.

What the project gives them:

- **A CI named `CI`, in `.github/workflows/ci.yml`,** which listens for `main-changed` (`repository_dispatch`) as well as for pushes, and announces its result on `main` as the template's does: `main-failed` when a check failed, `main-passed` when all passed. Without the announcement, nothing starts the fixer. Its Fix CI listens for `main-passed` too and cleans up itself, as this template can't add a job to that CI.
- **Its own composite action at `.github/actions/setup`,** which runs with `full: "true"` before Claude starts, and sets up everything the check command needs.

## Layering

A template for one kind of project, such as a web app on Cloudflare, is a separate Copier template applied to the same project after this one, with its own answers file (`_answers_file` in its `copier.yml`), so each can be updated on its own. The answers file must be named `.copier-answers.<name>.yml`: that is how `scripts/update-templates.ts` finds the layer, so a layer adds nothing to be updated with the rest. It adds its own files and puts its rules for Claude in `.claude/rules/`, which Claude Code loads like `CLAUDE.md`.

## Test

`scripts/test-template.sh` renders a project with the default answers, and one with the app at the root and its own CI, and checks each: the workflows are valid and call the shared ones correctly (with its own CI, the callers of `fix-ci.yml` and `dependabot-after-ci.yml`, with its answers), the hook tests and `npm run check` pass, the pre-commit hook formats staged files, and `scripts/update-templates.ts` updates a base and a layer in order, refuses a dirty tree and stops at a conflict. CI runs it on every push.
