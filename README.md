# project-template

The working rules, Claude Code hooks and GitHub workflows that every project of Michal's shares, as a [Copier](https://copier.readthedocs.io) template. It holds only what is generic; anything tied to one project or one platform lives in that project or in a template layered on top.

## Use

```sh
uvx copier copy gh:michaltalaga/project-template my-project   # new project
uvx copier update                                             # in a project: pull in this template's changes
```

Copier asks for the project's name, the owner's name, the app's folder (`.` when the app is the repository's root), whether the project runs its own CI, and the Node version, and keeps the answers in the project's `.copier-answers.yml`. An existing project adopts the template the same way: `uvx copier copy` in its folder, keeping its own version of each file it has changed. The project's README lists the one-time GitHub setup.

## What a project gets

- Rules for Claude in `CLAUDE.md`: how we work, clean code, TypeScript only, the provider model, hooks, tests and docs.
- Shared memory in `docs/memory.md`, and a Claude Code hook that blocks Claude's machine-local memory so notes land there.
- A Claude Code hook that formats (dprint, with no line length limit) and lint-fixes (oxlint) every file Claude edits in the app, and a pre-commit hook that does the same.
- CI that runs the full check on every push to `main`, except one that changes only Markdown outside the app. An app whose check is slow splits it into `ci:<part>` scripts, which run on several machines at once. When it fails, Claude tries once to fix `main`, and opens an issue when it can't.
- Workflows that hand work on by events (below), so none of them names another.
- Dependabot, for versions at least a week old, whose PRs merge when the check passes; when it fails, Claude tries to fix the PR.
- A weekly docs cleanup by Claude, as one PR for the owner to review.

## How changes reach projects

- **Workflows.** A project's workflows only call the shared workflows in `.github/workflows/` here, at `@main`. A change here reaches every project at once, so a shared workflow must stay compatible with the callers projects already have.
- **Everything else** is copied into the project, and `uvx copier update` merges later changes into it. The project's `README.md` and the app's `package.json` belong to the project after the first copy, and updates leave them alone.

## Events

GitHub starts no workflow for what a run does with its own token, such as a push to `main` or `live`, but it always starts the workflows that listen for a `repository_dispatch` event. So a workflow that did something announces it with the shared action `.github/actions/announce`, and any workflow that should follow listens for that event. Neither knows the other, and no key beyond the run's own is needed.

| Event | Announced by | Means |
| --- | --- | --- |
| `main-changed` | a workflow that pushed or merged into `main` (the fixers, the Dependabot merge) | CI should test `main`. CI listens for it as well as for pushes. |
| `main-passed`, `main-failed` | CI's last job, on `main` | CI's result, with the commit and the run. Fix CI listens for `main-failed`; a template layered on top may listen for `main-passed`, such as to deploy. |
| `live-moved` | whatever moves a branch `live` forward | The commit now live, for workflows that follow a deploy, such as a release. |

An event starts the workflow as `main` holds it, so a listener takes the commit from the event, not from the run. Only those who may push to the repository can send one.

## A project with its own CI

A project whose own CI checks pull requests, rather than one Node app with `npm run check`, answers yes to Copier's question about its own CI: it then gets no `ci.yml`, CI fixer, Dependabot check, Dependabot fixer or `.github/dependabot.yml` from here, and keeps its own. Its CI listens for `main-changed` (`repository_dispatch`) as well as for pushes, and announces its result on `main` as the template's does. It can still use the shared Dependabot workflows. It calls `dependabot-after-ci.yml` each time its CI ends, in place of the Dependabot check: a Dependabot PR merges once that CI passed on it, and a failing one goes to Claude through `fix-dependabot.yml`. Either way, with `announce: true` the merge is then announced as `main-changed`; without it, the CI is started by name, as callers made before the events still expect.

```yaml
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
permissions:
  contents: read
jobs:
  dependabot:
    uses: michaltalaga/project-template/.github/workflows/dependabot-after-ci.yml@main
    permissions:
      actions: write
      contents: write
      pull-requests: write
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
    with:
      check-command: npm test   # what Claude runs to find the failure and check its fix
      announce: true
```

To have Claude fix its CI when it fails on `main`, it calls `fix-ci.yml` from a workflow of its own that listens for `main-failed` (`repository_dispatch`), with `app-dir`, `setup: project` and its `check-command`, and the permissions `actions`, `contents` and `issues: write`.

Before Claude starts, the project's own composite action at `.github/actions/setup` runs with `full: "true"`, and sets up everything `check-command` needs. `allowed-tools` lets Claude run more than npm, such as `Bash(dotnet:*)`. The project keeps its own `.github/dependabot.yml`.

## Layering

A template for one kind of project, such as a web app on Cloudflare, is a separate Copier template applied to the same project after this one, with its own answers file (`_answers_file` in its `copier.yml`), so each can be updated on its own. It adds its own files and puts its rules for Claude in `.claude/rules/`, which Claude Code loads like `CLAUDE.md`.

## Test

`scripts/test-template.sh` renders a project with the default answers, and one with the app at the root and its own CI, and checks each: the workflows are valid and call the shared ones correctly (callers of `dependabot-after-ci.yml` and `fix-ci.yml` with the project's own setup too), the hook tests and `npm run check` pass, and the pre-commit hook formats staged files. CI runs it on every push.
