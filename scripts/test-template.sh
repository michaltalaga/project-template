#!/usr/bin/env bash
# Renders the template into temporary folders and checks that each new project works: once with
# the default answers, and once with the app at the repository's root and a CI of the project's own.
# Each time: its workflows are valid and call the shared ones with the right inputs, npm ci takes its lock file, its hook
# tests and `npm run check` pass, its cloud environment setup runs every piece in order and goes on after
# a failure, its pre-commit hook formats staged files, and copying the template again leaves the
# app's package.json alone. With its own CI, also: it gets the CI fixer and Dependabot's caller, with
# its answers. With the defaults, also: a newer commit cancels the CI run of an older one; lint tells node:test calls from forgotten awaits,
# and neither the project nor the template holds a JavaScript file. Then: the CI fixer announces only fixes of its own that
# it pushed, and closes its issues once the check they tell of passes; an announcement carries the commit's title; and in a project made from two
# stand-in templates: scripts/update-templates.ts updates the base, then the layer, each in a commit of
# its own, refuses a working tree with changes, and stops at a conflict.
# Needs node, npm, git, uv, jq and shellcheck.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK_ALL=$(mktemp -d)
trap 'rm -rf "$WORK_ALL"' EXIT

step() { printf '\n== %s: %s\n' "$VARIANT" "$1"; }
# caller_inputs <workflow>: the inputs (with:) its one job passes to a shared workflow, as JSON with sorted keys.
caller_inputs() { uvx --quiet --with pyyaml python -I -c 'import json, sys, yaml; print(json.dumps(next(iter(yaml.safe_load(open(sys.argv[1]))["jobs"].values()))["with"], sort_keys=True, separators=(",", ":")))' "$1"; }

# workflow_part <workflow> <key>: what a workflow holds under a top-level key, as JSON with sorted keys.
workflow_part() { uvx --quiet --with pyyaml python -I -c 'import json, sys, yaml; print(json.dumps(yaml.safe_load(open(sys.argv[1])).get(sys.argv[2]), sort_keys=True, separators=(",", ":")))' "$1" "$2"; }

# check_project <variant> <app_dir> <own_ci>. Its body keeps no indent, so the heredocs in it stay as they are.
check_project() {
VARIANT=$1
local app_dir=$2 own_ci=$3
WORK="$WORK_ALL/$VARIANT"
PROJECT="$WORK/project"
if [ "$app_dir" = . ]; then APP="$PROJECT"; APP_PATH=""; else APP="$PROJECT/$app_dir"; APP_PATH="$app_dir/"; fi
ANSWERS=(--data project_name="Template Test" --data app_dir="$app_dir" --data own_ci="$own_ci")
# A project with its own CI: a check command and tools that need quoting in YAML.
OWN_CHECK="npm test && npm run e2e -- --grep 'it: works'"
OWN_TOOLS="Bash(dotnet:*),Bash(make:*)"
if [ "$own_ci" = true ]; then ANSWERS+=(--data check_command="$OWN_CHECK" --data claude_tools="$OWN_TOOLS"); fi

step "Render the template"
uvx copier copy --quiet --defaults --vcs-ref HEAD "${ANSWERS[@]}" "$ROOT" "$PROJECT"

step "The template's CI and Dependabot files come only to a project without its own CI"
for file in .github/workflows/ci.yml .github/workflows/dependabot-check.yml .github/workflows/fix-dependabot.yml .github/dependabot.yml; do
  if [ "$own_ci" = true ] && [ -e "$PROJECT/$file" ]; then echo "A project with its own CI got $file"; exit 1; fi
  if [ "$own_ci" = false ] && [ ! -e "$PROJECT/$file" ]; then echo "A project without its own CI has no $file"; exit 1; fi
done

step "Every project gets the CI fixer; one with its own CI, the caller of dependabot-after-ci.yml, with its answers"
[ -e "$PROJECT/.github/workflows/fix-ci.yml" ] || { echo "No .github/workflows/fix-ci.yml"; exit 1; }
if [ "$own_ci" = true ]; then
  expected=$(jq -cn --arg dir "$app_dir" --arg check "$OWN_CHECK" --arg tools "$OWN_TOOLS" '{"app-dir": $dir, "setup": "project", "check-command": $check, "allowed-tools": $tools, "tests-job": ""}' | jq -cS .)
  [ "$(caller_inputs "$PROJECT/.github/workflows/fix-ci.yml")" = "$expected" ] || { echo "fix-ci.yml's inputs: $(caller_inputs "$PROJECT/.github/workflows/fix-ci.yml")"; exit 1; }
  expected=$(jq -cn --arg dir "$app_dir" --arg check "$OWN_CHECK" --arg tools "$OWN_TOOLS" '{"app-dir": $dir, "check-command": $check, "allowed-tools": $tools, "announce": true}' | jq -cS .)
  [ "$(caller_inputs "$PROJECT/.github/workflows/dependabot.yml")" = "$expected" ] || { echo "dependabot.yml's inputs: $(caller_inputs "$PROJECT/.github/workflows/dependabot.yml")"; exit 1; }
elif [ -e "$PROJECT/.github/workflows/dependabot.yml" ]; then
  echo "A project without its own CI got .github/workflows/dependabot.yml"; exit 1
fi

step "A newer commit cancels the CI run of an older one, and nothing goes on in a cancelled run"
if [ "$own_ci" = false ]; then
  # shellcheck disable=SC2016 # the expression is GitHub's, not the shell's
  [ "$(workflow_part "$PROJECT/.github/workflows/ci.yml" concurrency)" = '{"cancel-in-progress":true,"group":"ci-${{ github.ref }}"}' ] || { echo "ci.yml's concurrency: $(workflow_part "$PROJECT/.github/workflows/ci.yml" concurrency)"; exit 1; }
fi
# A job on always() also runs once its run is cancelled, and then takes the parts that were cancelled for failures.
if grep -nE '^    if:.*always\(\)' "$ROOT"/.github/workflows/*.yml "$PROJECT"/.github/workflows/*.yml; then echo "Use !cancelled() in place of always()"; exit 1; fi

step "A newer result of CI ends the fix under way, and starts one only when it failed"
[ "$(workflow_part "$PROJECT/.github/workflows/fix-ci.yml" concurrency)" = '{"cancel-in-progress":true,"group":"fix-ci"}' ] || { echo "fix-ci.yml's concurrency: $(workflow_part "$PROJECT/.github/workflows/fix-ci.yml" concurrency)"; exit 1; }
grep -qF 'types: [main-failed, main-passed]' "$PROJECT/.github/workflows/fix-ci.yml" || { echo "fix-ci.yml doesn't listen for both results of CI"; exit 1; }

step "Lint the workflows, with the shared ones wired in locally"
LINT="$WORK/lint/.github/workflows"
mkdir -p "$LINT"
for file in "$ROOT"/.github/workflows/*.yml; do cp "$file" "$LINT/shared-$(basename "$file")"; done
cp "$PROJECT"/.github/workflows/*.yml "$LINT/"
# The own setup action that a project with its own CI has, which its callers run.
mkdir -p "$WORK/lint/.github/actions/setup"
cat > "$WORK/lint/.github/actions/setup/action.yml" <<'YAML'
name: Set up the project
description: A project's own setup, which fix-dependabot.yml and fix-ci.yml run with full "true" when their setup is "project"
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
# The shared actions too, so their inputs are checked where they are used.
cp -r "$ROOT"/.github/actions/* "$WORK/lint/.github/actions/"
sed -i 's#michaltalaga/project-template/\.github/actions/\([a-z-]*\)@main#./.github/actions/\1#' "$LINT"/*.yml
git -C "$WORK/lint" init --quiet
(cd "$WORK/lint" && uvx --from actionlint-py actionlint)

step "Install the app"
git -C "$PROJECT" init --quiet --initial-branch main
(cd "$APP" && npm install --no-audit --no-fund --loglevel error)

step "npm ci takes the lock file npm install wrote, as CI and the fixers install from it"
(cd "$APP" && npm ci --no-audit --no-fund --loglevel error)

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
formatted=$(git -C "$PROJECT" show "HEAD:${APP_PATH}src/messy.ts")
[ "$formatted" = "export const a = { b: 1, c: 2 };" ] || { echo "Not formatted: $formatted"; exit 1; }

step "Copying the template again leaves the app's package.json alone"
sed -i 's/"private": true,/"private": true,\n  "ownedByTheProject": true,/' "$APP/package.json"
uvx copier copy --quiet --defaults --overwrite --vcs-ref HEAD "${ANSWERS[@]}" "$ROOT" "$PROJECT"
grep -q '"ownedByTheProject": true' "$APP/package.json" || { echo "Copying the template again replaced the app's package.json"; exit 1; }
}

check_project root-app-own-ci . true
check_project default app false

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

VARIANT=fix-ci
FIX="$WORK_ALL/fix-ci"
mkdir -p "$FIX"
FIXER="$ROOT/.github/workflows/fix-ci.yml"
step "The CI fixer knows its own commits: by the email Claude's action makes of the id and the name it is given"
uvx --quiet --with pyyaml python -I -c '
import sys, yaml
workflow = yaml.safe_load(open(sys.argv[1]))
env = workflow["env"]
given = next(step["with"] for step in workflow["jobs"]["fix"]["steps"] if step.get("uses", "").startswith("anthropics/claude-code-action@"))
if (given.get("bot_id"), given.get("bot_name")) != ("${{ env.BOT_ID }}", "${{ env.BOT_NAME }}"): sys.exit("The action is not given BOT_ID and BOT_NAME")
if env["BOT_EMAIL"] != "%s+%s@users.noreply.github.com" % (env["BOT_ID"], env["BOT_NAME"]): sys.exit("BOT_EMAIL is not the email of BOT_ID and BOT_NAME")
' "$FIXER"

step "The CI fixer announces a fix only when it pushed a commit of its own"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["fix"]["steps"] if step.get("id") == "pushed"))' "$FIXER" > "$FIX/pushed.sh"
BOT=$(workflow_part "$FIXER" env | jq -r .BOT_EMAIL)
commit_as() { git -C "$1" -c user.name=test -c user.email="$2" commit --quiet --allow-empty -m "By $2"; }
git init --quiet --bare --initial-branch main "$FIX/origin.git"
git clone --quiet "$FIX/origin.git" "$FIX/person" 2> /dev/null
git -C "$FIX/person" switch --quiet --orphan main
commit_as "$FIX/person" person@example.com
git -C "$FIX/person" push --quiet origin main
git clone --quiet "$FIX/origin.git" "$FIX/fixer"
before=$(git -C "$FIX/fixer" rev-parse HEAD)
# announces: what the step says of the fixer's folder as it is now, "yes" or "no".
announces() {
  : > "$FIX/output"
  (cd "$FIX/fixer" && BRANCH=main BEFORE="$before" BOT_EMAIL="$BOT" GITHUB_EVENT_NAME=repository_dispatch GITHUB_OUTPUT="$FIX/output" bash -e "$FIX/pushed.sh" > /dev/null)
  if grep -qx announce=true "$FIX/output"; then echo yes; else echo no; fi
}
[ "$(announces)" = no ] || { echo "It announced a fix when there was no commit"; exit 1; }
commit_as "$FIX/person" person@example.com
git -C "$FIX/person" push --quiet origin main
git -C "$FIX/fixer" pull --quiet
[ "$(announces)" = no ] || { echo "It announced a commit of someone else's as its fix"; exit 1; }
commit_as "$FIX/fixer" "$BOT"
[ "$(announces)" = no ] || { echo "It announced a fix that it didn't push"; exit 1; }
git -C "$FIX/fixer" push --quiet origin main
[ "$(announces)" = yes ] || { echo "It didn't announce the fix it pushed"; exit 1; }

step "A check that passes closes the CI fixer's issues about it, and no others"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["close-issues"]["steps"] if step.get("id") == "close"))' "$FIXER" > "$FIX/close.sh"
mkdir -p "$FIX/bin"
# A stand-in for gh: run 7 is of workflow 11, issues 1 and 4 tell of that one, and it writes down each issue closed.
cat > "$FIX/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "api "*/actions/runs/7) echo '{"workflow_id":11,"name":"CI","head_sha":"0123456789","html_url":"https://example.com/7"}' ;;
  "api "*/issues\?*) echo '[{"number":1,"body":"Why.\n<!-- failing check: 11 -->"},{"number":2,"body":"Another check.\n<!-- failing check: 112 -->"},{"number":3,"body":null},{"number":4,"body":"<!-- failing check: 11 -->\n"},{"number":5,"body":"<!-- failing check: 11 -->","pull_request":{}}]' ;;
  "issue close") echo "$3" >> "$CLOSED" ;;
  *) echo "Unexpected: gh $*" >&2; exit 1 ;;
esac
SH
chmod +x "$FIX/bin/gh"
# closed <run>: the issues closed when that run is announced as passed.
closed() {
  : > "$FIX/closed"
  PATH="$FIX/bin:$PATH" CLOSED="$FIX/closed" RUN_ID="$1" GITHUB_REPOSITORY=owner/name bash -e "$FIX/close.sh" > /dev/null
  tr '\n' ' ' < "$FIX/closed"
}
[ "$(closed 7)" = "1 4 " ] || { echo "It closed: $(closed 7)"; exit 1; }
[ -z "$(closed "")" ] || { echo "It closed issues when the event named no run"; exit 1; }
[ "$(grep -c '<!-- failing check: ' "$FIXER")" = 3 ] || { echo "The mark is not in all three places: both kinds of issue, and where they are closed"; exit 1; }

VARIANT=announce
ANNOUNCE="$WORK_ALL/announce"
mkdir -p "$ANNOUNCE/bin"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["runs"]["steps"][0]["run"])' "$ROOT/.github/actions/announce/action.yml" > "$ANNOUNCE/run.sh"
# A stand-in for gh: it gives the commit's title, or fails to when TITLE is empty, and writes down the event sent.
cat > "$ANNOUNCE/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$2" in
  */commits/*) if [ -n "$TITLE" ]; then echo "$TITLE"; else echo '{"message":"Not Found"}'; exit 1; fi ;;
  */dispatches) printf '%s\n' "$@" > "$SENT" ;;
esac
SH
chmod +x "$ANNOUNCE/bin/gh"
# announced <title>: the title the event carries when GitHub gives this one for the commit.
announced() {
  rm -f "$ANNOUNCE/sent"
  PATH="$ANNOUNCE/bin:$PATH" TITLE="$1" SENT="$ANNOUNCE/sent" EVENT=main-changed COMMIT="" RUN="" GITHUB_REPOSITORY=owner/name GITHUB_STEP_SUMMARY=/dev/null bash -e "$ANNOUNCE/run.sh" > /dev/null
  sed -n 's/^client_payload\[title\]=//p' "$ANNOUNCE/sent"
}
step "An announcement carries the commit's title, and is sent without one too"
[ "$(announced "Fix it: \"quoted\" & all")" = 'Fix it: "quoted" & all' ] || { echo "The title came out as: $(announced "Fix it: \"quoted\" & all")"; exit 1; }
[ -z "$(announced "")" ] && [ -s "$ANNOUNCE/sent" ] || { echo "Without a title, the event wasn't sent, or not without one"; exit 1; }

VARIANT=update-templates
UPDATE="$WORK_ALL/update-templates"
BASE="$UPDATE/base"
LAYER="$UPDATE/layer"
TARGET="$UPDATE/project"
commit_all() { git -C "$1" add --all && git -C "$1" -c user.name=test -c user.email=test@example.com commit --quiet -m "$2"; }
# make_template <folder> <answers file> <file>: a Copier template, in a git repository of its own, that renders one file holding "one".
make_template() {
  mkdir -p "$1/template"
  printf '_subdirectory: template\n_answers_file: %s\n' "$2" > "$1/copier.yml"
  printf '{{ _copier_answers|to_nice_yaml -}}\n' > "$1/template/{{_copier_conf.answers_file}}.jinja"
  echo one > "$1/template/$3"
  git -C "$1" init --quiet --initial-branch main
  commit_all "$1" "Template"
}
# change_template <folder> <file> <content>: a new version of the template.
change_template() { echo "$3" > "$1/template/$2"; commit_all "$1" "Change $2"; }
run_update() { (cd "$TARGET" && GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com node scripts/update-templates.ts); }
changed_in() { git -C "$TARGET" diff --name-only "$1" "$2" | sort | tr '\n' ' '; }

step "A project made from a base template and a layer, with the update script"
make_template "$BASE" .copier-answers.yml base.txt
make_template "$LAYER" .copier-answers.layer.yml layer.txt
mkdir -p "$TARGET/scripts"
cp "$ROOT/template/scripts/update-templates.ts" "$TARGET/scripts/"
git -C "$TARGET" init --quiet --initial-branch main
uvx copier copy --quiet --defaults "$BASE" "$TARGET"
uvx copier copy --quiet --defaults "$LAYER" "$TARGET"
commit_all "$TARGET" "Project"

step "It refuses a working tree with changes"
echo dirty > "$TARGET/dirty.txt"
before=$(git -C "$TARGET" rev-parse HEAD)
if run_update > /dev/null 2>&1; then echo "It updated a working tree with changes"; exit 1; fi
[ "$(git -C "$TARGET" rev-parse HEAD)" = "$before" ] || { echo "It committed in a working tree with changes"; exit 1; }
rm "$TARGET/dirty.txt"

step "It updates the base, then the layer, each in a commit of its own"
change_template "$BASE" base.txt two
change_template "$LAYER" layer.txt two
run_update
[ "$(cat "$TARGET/base.txt") $(cat "$TARGET/layer.txt")" = "two two" ] || { echo "Not updated: base.txt and layer.txt hold $(cat "$TARGET/base.txt") $(cat "$TARGET/layer.txt")"; exit 1; }
[ "$(changed_in HEAD~2 HEAD~1)" = ".copier-answers.yml base.txt " ] || { echo "The first commit changed: $(changed_in HEAD~2 HEAD~1)"; exit 1; }
[ "$(changed_in HEAD~1 HEAD)" = ".copier-answers.layer.yml layer.txt " ] || { echo "The second commit changed: $(changed_in HEAD~1 HEAD)"; exit 1; }
[ -z "$(git -C "$TARGET" status --porcelain)" ] || { echo "It left changes uncommitted"; exit 1; }

step "With every template up to date, it commits nothing"
before=$(git -C "$TARGET" rev-parse HEAD)
run_update > /dev/null
[ "$(git -C "$TARGET" rev-parse HEAD)" = "$before" ] || { echo "It committed with nothing to update"; exit 1; }

step "It stops at a conflict, uncommitted"
echo mine > "$TARGET/layer.txt"
commit_all "$TARGET" "The project's own layer.txt"
change_template "$LAYER" layer.txt three
before=$(git -C "$TARGET" rev-parse HEAD)
if run_update > /dev/null 2>&1; then echo "It went on after a conflict"; exit 1; fi
grep -q '^<<<<<<< ' "$TARGET/layer.txt" || { echo "No conflict in layer.txt: $(cat "$TARGET/layer.txt")"; exit 1; }
[ "$(git -C "$TARGET" rev-parse HEAD)" = "$before" ] || { echo "It committed a conflict"; exit 1; }

VARIANT=all
step "All passed"
