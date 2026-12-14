#!/usr/bin/env bash
# Renders the template with its default answers into a temporary folder and checks that the new
# project works: its workflows are valid and call the shared ones with the right inputs, its hook
# tests and `npm run check` pass, its pre-commit hook formats staged files, and neither it nor the
# template holds a JavaScript file.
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
sed -i 's#michaltalaga/project-template/\.github/workflows/\([a-z-]*\.yml\)@main#./.github/workflows/shared-\1#' "$LINT"/*.yml
git -C "$WORK/lint" init --quiet
(cd "$WORK/lint" && uvx --from actionlint-py actionlint)

step "Install the app"
git -C "$PROJECT" init --quiet --initial-branch main
(cd "$APP" && npm install --no-audit --no-fund --loglevel error)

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

step "No JavaScript files, in the template or the project"
js=$( (git -C "$ROOT" ls-files; git -C "$PROJECT" ls-files) | grep -E '\.(js|mjs|cjs)(\.jinja)?$' || true)
[ -z "$js" ] || { echo "JavaScript files: $js"; exit 1; }

step "All passed"
