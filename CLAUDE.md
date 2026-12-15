# project-template: rules

This repository is a Copier template: the working rules, Claude Code hooks and GitHub workflows that every project shares. `template/` is what Copier renders into a project. The workflows and the action at the root of `.github/` are shared: projects call them at `@main`, so a push here changes every project's CI at once.

- The rules every project gets are imported at the end, and they apply here too. Read `{{ … }}` in them as this repository's values; the section on where rules come from is about projects, not this repository.
- Keep only what is generic. Anything tied to one project, one platform or one kind of app belongs in that project, or in a template layered on top of this one. Name no real project, not even as an example.
- A shared workflow must keep working for projects that haven't run `copier update` yet: add inputs with defaults, never rename or remove one.
- Before pushing, run `scripts/test-template.sh` (it renders a project and checks it). CI runs it too.

@docs/memory.md

@template/CLAUDE.md.jinja
