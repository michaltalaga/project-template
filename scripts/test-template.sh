#!/usr/bin/env bash
# Renders the template with its default answers into a temporary folder and checks that the new
# project works: its workflows are valid and call the shared ones with the right inputs, its hook
# tests and `npm run check` pass, its cloud environment setup runs every piece in order and goes on after
# a failure, its pre-commit hook formats staged files, lint tells node:test calls
# from forgotten awaits, and neither it nor the template holds a JavaScript file.
# Needs node, npm, git, uv and shellcheck.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PROJECT="$WORK/project"
APP="$PROJECT/app"

step() { printf '\n== %s\n' "$1"; }

step "Render the template"
uvx copier copy --quiet --defaults --vcs-ref HEAD --data project_name="Template Test" "$ROOT" "$PROJECT"

step "Lint the workflows, with the shared ones wired in locally"
LINT="$WORK/lint/.github/workflows"
mkdir -p "$LINT"
for file in "$ROOT"/.github/workflows/*.yml; do cp "$file" "$LINT/shared-$(basename "$file")"; done
cp "$PROJECT"/.github/workflows/*.yml "$LINT/"
# A project whose own CI checks pull requests: its caller of dependabot-after-ci.yml, and its own setup action.
cat > "$LINT/own-ci-dependabot.yml" <<'YAML'
name: Dependabot after CI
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
      check-command: npm test
YAML
mkdir -p "$WORK/lint/.github/actions/setup"
cat > "$WORK/lint/.github/actions/setup/action.yml" <<'YAML'
name: Set up the project
description: A project's own setup, which fix-dependabot.yml runs with full "true" when its setup is "project"
inputs:
  full:
    description: Set up everything the project's check needs ("true")
    default: "false"
runs:
  using: composite
  steps:
    - shell: bash
      run: echo "Everything set up for the check."
YAML
sed -i 's#michaltalaga/project-template/\.github/workflows/\([a-z-]*\.yml\)@main#./.github/workflows/shared-\1#' "$LINT"/*.yml
git -C "$WORK/lint" init --quiet
(cd "$WORK/lint" && uvx --from actionlint-py actionlint)

step "Install the app"
git -C "$PROJECT" init --quiet --initial-branch main
(cd "$APP" && npm install --no-audit --no-fund --loglevel error)

step "The cloud environment setup runs every piece in order, and goes on after one fails"
SETUP_LOG="$WORK/setup.log"
PIECES="$PROJECT/scripts/cloud-environment-setup.d"
printf 'echo first >> "%s"; exit 1\n' "$SETUP_LOG" > "$PIECES/00-fails.sh"
printf 'echo last >> "%s"\n' "$SETUP_LOG" > "$PIECES/99-last.sh"
# The line CLAUDE.md gives for the environment's field, run where the field runs: in the folder that holds the checkouts.
(cd "$WORK" && for setup in */scripts/cloud-environment-setup.sh; do [ ! -f "$setup" ] || bash "$setup"; done)
[ "$(cat "$SETUP_LOG")" = "$(printf 'first\nlast')" ] || { echo "The setup didn't run every piece in order: $(cat "$SETUP_LOG")"; exit 1; }
[ -d "$APP/node_modules" ] || { echo "The setup didn't install the app's packages."; exit 1; }
rm "$PIECES/00-fails.sh" "$PIECES/99-last.sh"
(cd "$PROJECT" && uvx --from shellcheck-py shellcheck --shell=bash scripts/cloud-environment-setup.sh scripts/cloud-environment-setup.d/*.sh)

step "Hook tests"
(cd "$PROJECT" && node --test .claude/hooks/*.test.ts)

step "npm run check"
(cd "$APP" && npm run check)

step "Pre-commit hook formats staged files"
mkdir -p "$APP/src"
printf 'export const a = {b:1,   c:2}\n' > "$APP/src/messy.ts"
git -C "$PROJECT" add --all
git -C "$PROJECT" -c user.name=test -c user.email=test@example.com commit --quiet -m "Template test"
formatted=$(git -C "$PROJECT" show HEAD:app/src/messy.ts)
[ "$formatted" = "export const a = { b: 1, c: 2 };" ] || { echo "Not formatted: $formatted"; exit 1; }

step "Lint lets node:test calls float, but not a forgotten await"
LINT_DIR="$APP/lint-test"
mkdir -p "$LINT_DIR"
cat > "$LINT_DIR/safe.test.ts" <<'TS'
import test, { describe } from "node:test";
describe("group", () => {
  test("case", () => {});
  test.skip("skipped", () => {});
});
TS
cat > "$LINT_DIR/unsafe.test.ts" <<'TS'
import assert from "node:assert/strict";
import { test } from "node:test";
test("forgets to await", () => {
  assert.rejects(Promise.reject(new Error("no")));
});
TS
(cd "$APP" && node_modules/.bin/oxlint lint-test/safe.test.ts) || { echo "node:test calls were flagged"; exit 1; }
unsafe=$(cd "$APP" && node_modules/.bin/oxlint lint-test/unsafe.test.ts || true)
grep -q no-floating-promises <<< "$unsafe" || { echo "A forgotten await was not flagged"; exit 1; }
rm -rf "$LINT_DIR"

step "No JavaScript files, in the template or the project"
js=$( (git -C "$ROOT" ls-files; git -C "$PROJECT" ls-files) | grep -E '\.(js|mjs|cjs)(\.jinja)?$' || true)
[ -z "$js" ] || { echo "JavaScript files: $js"; exit 1; }

step "All passed"
