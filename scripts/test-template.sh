#!/usr/bin/env bash
# Renders the template into temporary folders and checks that each new project works: once with
# the default answers, and once with the app at the repository's root and a CI of the project's own.
# Each time: its workflows are valid and call the shared ones with the right inputs, npm ci takes its lock file, its hook
# tests and `npm run check` pass, its cloud environment setup runs every piece in order and goes on after
# a failure, its pre-commit hook formats staged files, and copying the template again leaves the
# app's package.json alone. A third time only what differs when work is tested before it is in main: its workflows
# are valid, Claude's own pushes to main are refused, and one to a branch on its way there isn't, and a failing Dependabot PR goes to its CI fixer, not to one of its own. With its own CI,
# also: it gets the CI fixer and Dependabot's caller, with its answers. With the defaults, also: a newer commit cancels the CI run of an older one; lint tells node:test calls from forgotten awaits,
# and neither the project nor the template holds a JavaScript file. Then: the CI fixer announces only fixes of its own that
# it pushed, starts on a branch only while that stands at the commit that failed, and opens an issue when Claude left neither a fix nor an issue, nor started the run again; its issues are closed once the check they tell of passes;
# the Dependabot fixer starts only while the branch stands at the commit that failed, merges only a fix that passes, and otherwise says why on the PR;
# a branch that passed is merged into main, forward or beside newer work, and deleted, but not when it has moved on or conflicts with main; the issues about any other branch that main holds by then are closed too;
# one that conflicts already isn't even tested, unless only in the notes that both sides added, which are joined; the check runs nothing for a branch that changes only Markdown outside the app; gh asks again while GitHub can't be reached, and a fetch gives up when it stops sending; the docs cleanup goes through every doc, names the notes that are still long for a second run, keeps of each run only its own doc's changes, and tells how much is left; an announcement carries the commit's title; and in a project made from two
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

# job_part <workflow> <job> <key>: the same of one of its jobs.
job_part() { uvx --quiet --with pyyaml python -I -c 'import json, sys, yaml; print(json.dumps(yaml.safe_load(open(sys.argv[1]))["jobs"][sys.argv[2]].get(sys.argv[3]), sort_keys=True, separators=(",", ":")))' "$1" "$2" "$3"; }

# lint_workflows: checks the project's workflows with the shared ones and the shared actions wired in locally.
lint_workflows() {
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
}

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
elif [ "$(caller_inputs "$PROJECT/.github/workflows/dependabot-check.yml")" != "{\"announce\":true,\"app-dir\":\"$app_dir\"}" ]; then
  echo "dependabot-check.yml's inputs: $(caller_inputs "$PROJECT/.github/workflows/dependabot-check.yml")"; exit 1
fi

step "A newer commit cancels the CI run of an older one, and nothing goes on in a cancelled run"
if [ "$own_ci" = false ]; then
  # shellcheck disable=SC2016 # the expression is GitHub's, not the shell's
  [ "$(workflow_part "$PROJECT/.github/workflows/ci.yml" concurrency)" = '{"cancel-in-progress":true,"group":"ci-${{ github.ref }}"}' ] || { echo "ci.yml's concurrency: $(workflow_part "$PROJECT/.github/workflows/ci.yml" concurrency)"; exit 1; }
fi
# A job on always() also runs once its run is cancelled, and then takes the parts that were cancelled for failures.
if grep -nE '^    if:.*always\(\)' "$ROOT"/.github/workflows/*.yml "$PROJECT"/.github/workflows/*.yml; then echo "Use !cancelled() in place of always()"; exit 1; fi

step "Fix CI runs only when something failed, and a pass ends the fix under way by a job in the same group; one with its own CI has Fix CI listen for both"
fixer_group=$(workflow_part "$PROJECT/.github/workflows/fix-ci.yml" concurrency)
# shellcheck disable=SC2016 # the expression is GitHub's, not the shell's
[ "$fixer_group" = '{"cancel-in-progress":true,"group":"fix-ci-${{ github.event.client_payload.branch || '"'main'"' }}"}' ] || { echo "fix-ci.yml's concurrency: $fixer_group"; exit 1; }
if [ "$own_ci" = true ]; then
  grep -qF 'types: [main-failed, main-passed]' "$PROJECT/.github/workflows/fix-ci.yml" || { echo "fix-ci.yml doesn't listen for both results of CI"; exit 1; }
else
  grep -qF 'types: [main-failed]' "$PROJECT/.github/workflows/fix-ci.yml" || { echo "fix-ci.yml doesn't listen for failures alone"; exit 1; }
  [ "$(job_part "$PROJECT/.github/workflows/ci.yml" clean-up concurrency)" = '{"cancel-in-progress":true,"group":"fix-ci-main"}' ] || { echo "The clean-up's concurrency: $(job_part "$PROJECT/.github/workflows/ci.yml" clean-up concurrency)"; exit 1; }
fi

lint_workflows

step "Only a project that asks for it has its work tested before it is in main"
if [ -e "$PROJECT/.github/workflows/into-main.yml" ] || [ -e "$APP/.husky/pre-push" ]; then echo "It got into-main.yml or the pre-push hook"; exit 1; fi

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

VARIANT=test-before-main
WORK="$WORK_ALL/$VARIANT"
PROJECT="$WORK/project"
step "Render a project that has its work tested before it is in main"
uvx copier copy --quiet --defaults --vcs-ref HEAD --data project_name="Template Test" --data test_before_main=true "$ROOT" "$PROJECT"
grep -qF 'types: [main-failed, branch-failed]' "$PROJECT/.github/workflows/fix-ci.yml" || { echo "fix-ci.yml doesn't listen for failures of main and of branches alone"; exit 1; }
# shellcheck disable=SC2016 # the expression is GitHub's, not the shell's
[ "$(job_part "$PROJECT/.github/workflows/into-main.yml" clean-up concurrency)" = '{"cancel-in-progress":true,"group":"fix-ci-${{ matrix.branch }}"}' ] || { echo "The clean-up's concurrency: $(job_part "$PROJECT/.github/workflows/into-main.yml" clean-up concurrency)"; exit 1; }
step "There a failing Dependabot PR is handed to Fix CI, not to a fixer of its own"
[ ! -e "$PROJECT/.github/workflows/fix-dependabot.yml" ] || { echo "It got fix-dependabot.yml"; exit 1; }
[ "$(caller_inputs "$PROJECT/.github/workflows/dependabot-check.yml")" = '{"announce":true,"app-dir":"app","test-before-main":true}' ] || { echo "dependabot-check.yml's inputs: $(caller_inputs "$PROJECT/.github/workflows/dependabot-check.yml")"; exit 1; }
lint_workflows

step "Claude's own push to main is refused; one to a branch on its way there, a person's and a workflow's aren't"
HOOK="$PROJECT/app/.husky/pre-push"
# pushes <branch> [NAME=value…]: whether the hook lets a push to that branch through, "yes" or "no", in that environment.
pushes() {
  local branch=$1; shift
  if echo "refs/heads/work 1111 refs/heads/$branch 0000" | env -u CLAUDECODE -u GITHUB_ACTIONS "$@" sh -e "$HOOK" 2> /dev/null; then echo yes; else echo no; fi
}
[ "$(pushes main CLAUDECODE=1)" = no ] || { echo "Claude could push to main"; exit 1; }
[ "$(pushes to-main/topic CLAUDECODE=1)" = yes ] || { echo "Claude couldn't push a branch on its way into main"; exit 1; }
[ "$(pushes main)" = yes ] || { echo "A person couldn't push to main"; exit 1; }
[ "$(pushes main CLAUDECODE=1 GITHUB_ACTIONS=true)" = yes ] || { echo "A workflow couldn't push to main"; exit 1; }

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
ON_ITS_WAY=$(workflow_part "$FIXER" env | jq -r .ON_ITS_WAY)
export ON_ITS_WAY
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
grep -qx none=true "$FIX/output" || { echo "It didn't say that there is no fix"; exit 1; }
commit_as "$FIX/person" person@example.com
git -C "$FIX/person" push --quiet origin main
git -C "$FIX/fixer" pull --quiet
[ "$(announces)" = no ] || { echo "It announced a commit of someone else's as its fix"; exit 1; }
commit_as "$FIX/fixer" "$BOT"
[ "$(announces)" = no ] || { echo "It announced a fix that it didn't push"; exit 1; }
git -C "$FIX/fixer" push --quiet origin main
[ "$(announces)" = yes ] || { echo "It didn't announce the fix it pushed"; exit 1; }
! grep -q none= "$FIX/output" || { echo "It said that there is no fix beside the one it pushed"; exit 1; }

step "The CI fixer's fix of a branch on its way into main is announced with that branch; one that is gone by then, not at all"
git -C "$FIX/person" push --quiet origin HEAD:to-main/topic
git clone --quiet --branch to-main/topic "$FIX/origin.git" "$FIX/branch-fixer"
before=$(git -C "$FIX/branch-fixer" rev-parse HEAD)
commit_as "$FIX/branch-fixer" "$BOT"
git -C "$FIX/branch-fixer" push --quiet origin HEAD:to-main/topic
# branch_announced: what the step hands on of the branch the fixer worked on.
branch_announced() {
  : > "$FIX/output"
  (cd "$FIX/branch-fixer" && BRANCH=to-main/topic BEFORE="$before" BOT_EMAIL="$BOT" GITHUB_EVENT_NAME=repository_dispatch GITHUB_OUTPUT="$FIX/output" bash -e "$FIX/pushed.sh" > /dev/null 2>&1)
  tr '\n' ' ' < "$FIX/output"
}
[ "$(branch_announced)" = "announce=true branch=to-main/topic commit=$(git -C "$FIX/branch-fixer" rev-parse HEAD) " ] || { echo "It handed on: $(branch_announced)"; exit 1; }
git -C "$FIX/person" push --quiet origin --delete to-main/topic
[ -z "$(branch_announced)" ] || { echo "It announced a branch that is gone"; exit 1; }

step "The CI fixer starts on a branch only while it stands at the commit that failed, and reports its own"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["fix"]["steps"] if step.get("id") == "gate"))' "$FIXER" > "$FIX/gate.sh"
mkdir -p "$FIX/gate-bin"
# A stand-in for gh: it knows only which job of run 7 failed, and where the branch stands, or that it is gone when TIP is empty.
cat > "$FIX/gate-bin/gh" <<'SH'
#!/usr/bin/env bash
case "$2" in
  */actions/runs/7/jobs*) jq -n --arg failed "$FAILED" '{jobs: [{name: "Into main / Which branch", conclusion: "success"}, {name: $failed, conclusion: "failure"}]}' ;;
  *) [ -n "$TIP" ] || { echo '{"message":"Not Found"}'; exit 1; }; echo "$TIP" ;;
esac
SH
chmod +x "$FIX/gate-bin/gh"
# gate <tip> <author> [job] [branch]: what the step decides about a failure of that job at commit aaa.
gate() {
  : > "$FIX/output"
  PATH="$FIX/gate-bin:$PATH" TIP="$1" HEAD_AUTHOR="$2" FAILED="${3:-Into main / check / Tests}" RUN_ID=7 HEAD_SHA=aaa BRANCH="${4:-to-main/topic}" BOT_EMAIL="$BOT" GITHUB_REPOSITORY=owner/name GITHUB_OUTPUT="$FIX/output" bash -e "$FIX/gate.sh" > /dev/null
  tr '\n' ' ' < "$FIX/output"
}
[ "$(gate aaa person@example.com)" = "fix=true report=false " ] || { echo "A failed branch: $(gate aaa person@example.com)"; exit 1; }
[ "$(gate aaa dependabot@example.com "dependabot / check / Tests" dependabot/npm/app/x-2.0.0)" = "fix=true report=false " ] || { echo "A failed update: $(gate aaa dependabot@example.com "dependabot / check / Tests" dependabot/npm/app/x-2.0.0)"; exit 1; }
[ "$(gate aaa "$BOT")" = "fix=false report=true " ] || { echo "A failed fix of its own: $(gate aaa "$BOT")"; exit 1; }
for job in "Look for conflicts with main" "Merge into main"; do
  [ "$(gate aaa "$BOT" "Into main / $job")" = "fix=true report=false " ] || { echo "Its own fix, which a newer main conflicts with: $(gate aaa "$BOT" "Into main / $job")"; exit 1; }
done
[ "$(gate bbb person@example.com)$(gate "" person@example.com)" = "fix=false report=false fix=false report=false " ] || { echo "A branch that moved on, then one that is gone: $(gate bbb person@example.com)$(gate "" person@example.com)"; exit 1; }

step "The CI fixer opens an issue when Claude left neither a fix nor an issue, saying why it ended"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["fix"]["steps"] if step.get("id") == "silent"))' "$FIXER" > "$FIX/silent.sh"
mkdir -p "$FIX/silent-bin"
# A stand-in for gh: the issues changed since Claude started are in ISSUES, listed from the look numbered LISTED_AT on, run 7 is at its try NOW,
# and an issue it opens is written down.
cat > "$FIX/silent-bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "api "*/issues\?*since=2026-01-01T00:00:00Z*) echo >> "$LOOKS"; if [ "$(wc -l < "$LOOKS")" -ge "${LISTED_AT:-1}" ]; then echo "$ISSUES"; else echo '[]'; fi ;;
  "api "*/actions/runs/7) echo "$NOW" ;;
  "issue create") cat > "$OPENED" ;;
  *) echo "Unexpected: gh $*" >&2; exit 1 ;;
esac
SH
# Nobody waits here between one look and the next.
printf '#!/usr/bin/env bash\n' > "$FIX/silent-bin/sleep"
chmod +x "$FIX/silent-bin/gh" "$FIX/silent-bin/sleep"
git -C "$FIX/person" push --quiet origin HEAD:to-main/silent
git clone --quiet --branch to-main/silent "$FIX/origin.git" "$FIX/silent"
before=$(git -C "$FIX/silent" rev-parse HEAD)
# last_words [what Claude said, a file]: the Markdown that the shared action makes of it.
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["runs"]["steps"][0]["run"])' "$ROOT/.github/actions/last-words/action.yml" > "$FIX/words.sh"
last_words() {
  : > "$FIX/output"
  FILE="${1:-}" GITHUB_OUTPUT="$FIX/output" bash -eo pipefail "$FIX/words.sh"
  sed '1d;$d' "$FIX/output"
}
echo '[{"type":"system"},{"type":"result","result":"I wait for the tests.\nThey run.","permission_denials":[{"tool_name":"Bash","tool_input":{"command":"sleep 60\necho done"}},{"tool_name":"WebFetch","tool_input":{}}]}]' > "$FIX/said.json"
# told_of <issues> [what Claude said, a file] [the try that failed] [the try the run is at now]: the issue opened, if any.
told_of() {
  : > "$FIX/opened"
  : > "$FIX/looks"
  (cd "$FIX/silent" && PATH="$FIX/silent-bin:$PATH" ISSUES="$1" LOOKS="$FIX/looks" SAID="$(last_words "${2:-}")" ATTEMPT="${3:-1}" NOW="${4:-${3:-1}}" RUN_ID=7 OPENED="$FIX/opened" BRANCH=to-main/silent BEFORE="$before" SINCE=2026-01-01T00:00:00Z RUN_URL=https://example.com/7 CHECK="11 to-main/silent" THIS_RUN=https://example.com/8 GITHUB_REPOSITORY=owner/name bash -eo pipefail "$FIX/silent.sh" > /dev/null)
  cat "$FIX/opened"
}
issue=$(told_of '[{"number":1,"body":"<!-- failing check: 11 -->"}]' "$FIX/said.json")
for part in 'https://example.com/8' '> I wait for the tests.' '> They run.' '    sleep 60' '    WebFetch' '<!-- failing check: 11 to-main/silent -->'; do
  grep -qF -- "$part" <<< "$issue" || { echo "The issue lacks \"$part\": $issue"; exit 1; }
done
[ -n "$(told_of '[]')" ] || { echo "It opened no issue when Claude said nothing at all"; exit 1; }
[ -z "$(told_of '[{"number":1,"body":"Why.\n<!-- failing check: 11 to-main/silent -->"}]')" ] || { echo "It opened a second issue about what Claude had told of"; exit 1; }
[ -z "$(LISTED_AT=3 told_of '[{"number":1,"body":"<!-- failing check: 11 to-main/silent -->"}]')" ] || { echo "It opened a second issue about one that GitHub listed late"; exit 1; }
[ -z "$(told_of '[]' "" 1 2)" ] || { echo "It opened an issue about a run that Claude had started again"; exit 1; }
[ -n "$(told_of '[]' "" 2 3)" ] || { echo "It opened no issue about a run that failed again after it was started again"; exit 1; }
commit_as "$FIX/person" person@example.com
git -C "$FIX/person" push --quiet origin HEAD:to-main/silent
git -C "$FIX/silent" fetch --quiet
[ -z "$(told_of '[]')" ] || { echo "It opened an issue about a branch that someone changed meanwhile"; exit 1; }

step "A check that passes closes the CI fixer's issues about it, and no others"
CLOSER="$ROOT/.github/actions/close-issues/action.yml"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["runs"]["steps"][-1]["run"])' "$CLOSER" > "$FIX/close.sh"
mkdir -p "$FIX/bin"
# A stand-in for gh: run 7 is of workflow 11, ci.yml is workflow 20 and into-main.yml 11. Issues 1 and 4 tell of workflow 11, issue 6 of a
# branch that it checked, issue 7 of ci.yml, and issue 8 of that branch, which workflow 30 checked. It writes down each issue closed.
cat > "$FIX/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "api "*/actions/runs/7) if [ "$3" = --jq ]; then echo 11; else echo '{"workflow_id":11,"name":"CI","head_sha":"0123456789","html_url":"https://example.com/7"}'; fi ;;
  "api "*/issues\?*) echo '[{"number":1,"body":"Why.\n<!-- failing check: 11 -->"},{"number":2,"body":"Another check.\n<!-- failing check: 112 -->"},{"number":3,"body":null},{"number":4,"body":"<!-- failing check: 11 -->\n"},{"number":5,"body":"<!-- failing check: 11 -->","pull_request":{}},{"number":6,"body":"<!-- failing check: 11 to-main/topic -->"},{"number":7,"body":"<!-- failing check: 20 -->"},{"number":8,"body":"<!-- failing check: 30 to-main/topic -->"},{"number":9,"body":"<!-- failing check: 11 to-main/topic-2 -->"}]' ;;
  "api "*/actions/workflows/ci.yml) echo 20 ;;
  "api "*/actions/workflows/into-main.yml | "api "*/actions/workflows/11) echo 11 ;;
  "issue close") echo "$3" >> "$CLOSED" ;;
  *) echo "Unexpected: gh $*" >&2; exit 1 ;;
esac
SH
chmod +x "$FIX/bin/gh"
# closed <workflow> <branch>: the issues closed when run 7 passed that workflow's check of that branch.
closed() {
  : > "$FIX/closed"
  PATH="$FIX/bin:$PATH" CLOSED="$FIX/closed" WORKFLOW="$1" BRANCH="$2" COMMIT="" RUN=7 GITHUB_REPOSITORY=owner/name bash -eo pipefail "$FIX/close.sh" > /dev/null
  tr '\n' ' ' < "$FIX/closed"
}
[ "$(closed 11 main)" = "1 4 " ] || { echo "It closed: $(closed 11 main)"; exit 1; }
[ "$(closed into-main.yml to-main/topic)" = "6 8 " ] || { echo "A merged branch closed: $(closed into-main.yml to-main/topic)"; exit 1; }
[ "$(closed ci.yml main)" = "7 " ] || { echo "A branch that is main now closed: $(closed ci.yml main)"; exit 1; }
[ "$(grep -c '<!-- failing check: ' "$FIXER")$(grep -c '<!-- failing check: ' "$CLOSER")" = 31 ] || { echo "The mark is not in all four places: the three kinds of issue, and where they are closed"; exit 1; }

step "For a caller that listens for passes too, the CI fixer finds the check that passed"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["close-issues"]["steps"] if step.get("id") == "check"))' "$FIXER" > "$FIX/check.sh"
# passed_check <run> <event> [branch]: the workflow whose issues are closed at that event, if any.
passed_check() {
  : > "$FIX/output"
  PATH="$FIX/bin:$PATH" RUN_ID="$1" EVENT="$2" BRANCH="${3:-}" CI_WORKFLOW=ci.yml GITHUB_REPOSITORY=owner/name GITHUB_OUTPUT="$FIX/output" bash -e "$FIX/check.sh" > /dev/null
  sed -n 's/^workflow=//p' "$FIX/output"
}
[ "$(passed_check 7 main-passed) $(passed_check 7 branch-merged to-main/topic) $(passed_check 7 main-passed to-main/topic)" = "11 11 ci.yml" ] || { echo "It found: $(passed_check 7 main-passed) $(passed_check 7 branch-merged to-main/topic) $(passed_check 7 main-passed to-main/topic)"; exit 1; }
[ -z "$(passed_check "" main-passed)" ] || { echo "It found a check when the event named no run"; exit 1; }

VARIANT=fix-dependabot
UPDATE_FIXER="$ROOT/.github/workflows/fix-dependabot.yml"
DEPENDABOT="$WORK_ALL/fix-dependabot"
mkdir -p "$DEPENDABOT/bin"
for id in gate test merge tell; do
  uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["fix"]["steps"] if step.get("id") == sys.argv[2]))' "$UPDATE_FIXER" "$id" | sed 's#${{ github.repository }}#owner/name#; s#${{ github.event.workflow_run.id }}#7#' > "$DEPENDABOT/$id.sh"
done
# A stand-in for gh: the tests of run 7 failed, the branch stands at TIP, the PR takes a merge at the second try, unless REFUSES says never,
# and what is merged or said on the PR is written down.
cat > "$DEPENDABOT/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "api "*/actions/runs/7/jobs*) echo '{"jobs":[{"name":"dependabot / check / Tests","conclusion":"failure"}]}' ;;
  "api "*/git/ref/heads/*) [ -n "$TIP" ] || { echo '{"message":"Not Found"}'; exit 1; }; echo "$TIP" ;;
  "pr merge") [ -z "$REFUSES" ] && [ -e "$DONE/tried" ] || { touch "$DONE/tried"; exit 1; }; echo "$*" > "$DONE/merged" ;;
  "pr comment") cat > "$DONE/comment" ;;
  *) echo "Unexpected: gh $*" >&2; exit 1 ;;
esac
SH
chmod +x "$DEPENDABOT/bin/gh"

step "The Dependabot fixer starts only while the branch stands at the commit that failed"
# starts <tip>: whether it has Claude fix the failure at commit aaa.
starts() {
  : > "$DEPENDABOT/output"
  PATH="$DEPENDABOT/bin:$PATH" TIP="$1" TESTS_JOB=Tests BRANCH=dependabot/x HEAD_SHA=aaa GITHUB_OUTPUT="$DEPENDABOT/output" bash -e "$DEPENDABOT/gate.sh" > /dev/null
  sed -n 's/^tests_failed=//p' "$DEPENDABOT/output"
}
[ "$(starts aaa) $(starts bbb) $(starts "")" = "true false false" ] || { echo "It starts: $(starts aaa) $(starts bbb) $(starts "")"; exit 1; }

step "It merges a fix that passes; otherwise it says why on the PR and fails, unless Dependabot has moved the branch on"
# update_run <what Claude does, a command> <check command> [what happens meanwhile, a command]: runs the steps after Claude in a fresh
# clone, and prints what comes of the PR: "merged", "told" or "left alone".
update_run() {
  rm -rf "$DEPENDABOT/done" "$DEPENDABOT/origin.git" "$DEPENDABOT/work"
  mkdir "$DEPENDABOT/done"
  git init --quiet --bare --initial-branch main "$DEPENDABOT/origin.git"
  git -C "$FIX/person" push --quiet "$DEPENDABOT/origin.git" HEAD:refs/heads/dependabot/x
  git clone --quiet --branch dependabot/x "$DEPENDABOT/origin.git" "$DEPENDABOT/work"
  (
    cd "$DEPENDABOT/work"
    export PATH="$DEPENDABOT/bin:$PATH" DONE="$DEPENDABOT/done" REFUSES="${REFUSES:-}" PR=5 BRANCH=dependabot/x ATTEMPTS=2 GITHUB_REPOSITORY=owner/name GITHUB_OUTPUT="$DEPENDABOT/output" THIS_RUN=https://example.com/8
    export CHECK_COMMAND="$2" SAID="> Too large a rewrite." BEFORE
    export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL="$BOT" GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL="$BOT"
    BEFORE=$(git rev-parse HEAD)
    : > "$GITHUB_OUTPUT"
    eval "$1"
    bash -e "$DEPENDABOT/test.sh"
    eval "${3:-}"
    if grep -qx passed=true "$GITHUB_OUTPUT"; then bash -e "$DEPENDABOT/merge.sh"; fi
    if grep -qx merged=true "$GITHUB_OUTPUT"; then echo merged > "$DONE/end"; exit 0; fi
    FIXED=$(sed -n 's/^fixed=//p' "$GITHUB_OUTPUT") PASSED=$(sed -n 's/^passed=//p' "$GITHUB_OUTPUT")
    if FIXED=$FIXED PASSED=$PASSED bash -e "$DEPENDABOT/tell.sh"; then echo "left alone" > "$DONE/end"; else echo told > "$DONE/end"; fi
  ) > "$DEPENDABOT/log" 2>&1
  cat "$DEPENDABOT/done/end"
}
FIXES='echo fixed > fix.txt; git add fix.txt; git commit --quiet -m Fix'
MOVES_ON='git push --quiet --force origin "$(git commit-tree "HEAD^{tree}" -m Newer):refs/heads/dependabot/x"'
[ "$(update_run "$FIXES" "grep -q fixed fix.txt")" = merged ] || { echo "A fix that passes:"; cat "$DEPENDABOT/log"; exit 1; }
grep -q -- "--match-head-commit $(git --git-dir "$DEPENDABOT/origin.git" rev-parse dependabot/x) " "$DEPENDABOT/done/merged" || { echo "It merged another commit than the one it tested: $(cat "$DEPENDABOT/done/merged")"; exit 1; }
[ "$(update_run "$FIXES; echo later > fix.txt" "grep -q later fix.txt")" = told ] || { echo "It took what Claude didn't commit for a part of the fix"; exit 1; }
[ "$(update_run "$FIXES" false)" = told ] || { echo "A fix that fails:"; cat "$DEPENDABOT/log"; exit 1; }
[ "$(git --git-dir "$DEPENDABOT/origin.git" rev-list --count dependabot/x)" = "$(git -C "$FIX/person" rev-list --count HEAD)" ] || { echo "It pushed a fix that fails"; exit 1; }
[ "$(update_run : true)" = told ] || { echo "No fix:"; cat "$DEPENDABOT/log"; exit 1; }
for part in 'https://example.com/8' '> Too large a rewrite.'; do grep -qF -- "$part" "$DEPENDABOT/done/comment" || { echo "The comment lacks \"$part\": $(cat "$DEPENDABOT/done/comment")"; exit 1; }; done
[ "$(REFUSES=yes update_run "$FIXES" true)" = told ] || { echo "A PR that can't be merged:"; cat "$DEPENDABOT/log"; exit 1; }
[ "$(update_run "$FIXES" true "$MOVES_ON") $(update_run : true "$MOVES_ON")" = "left alone left alone" ] || { echo "A branch that Dependabot moved on:"; cat "$DEPENDABOT/log"; exit 1; }

VARIANT=into-main
MERGE="$WORK_ALL/into-main"
mkdir -p "$MERGE/bin"

step "Only a branch to-main/<topic> or one of Dependabot's goes into main this way, and Fix CI takes the same ones"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["jobs"]["branch"]["steps"][0]["run"])' "$ROOT/.github/workflows/into-main.yml" > "$MERGE/branch.sh"
# takes <branch>: whether the workflow goes on with that branch, and whether Fix CI takes it for one on its way into main.
takes() {
  local into=no fixer=no
  if NAME="$1" COMMIT=$(printf 'a%.0s' {1..40}) GITHUB_OUTPUT=/dev/null bash -e "$MERGE/branch.sh" > /dev/null; then into=yes; fi
  if [[ "$1" =~ $ON_ITS_WAY ]]; then fixer=yes; fi
  echo "$into $fixer"
}
for branch in to-main/topic dependabot/npm_and_yarn/app/x/y-2.2.0; do [ "$(takes "$branch")" = "yes yes" ] || { echo "$branch: $(takes "$branch")"; exit 1; }; done
for branch in main live topic to-main/ "to-main/a b" x/dependabot/y; do [ "$(takes "$branch")" = "no no" ] || { echo "$branch: $(takes "$branch")"; exit 1; }; done
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["merge"]["steps"] if step.get("id") == "merge"))' "$ROOT/.github/workflows/into-main.yml" > "$MERGE/merge.sh"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["merge"]["steps"] if step.get("id") == "others"))' "$ROOT/.github/workflows/into-main.yml" > "$MERGE/others.sh"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["parts"]["steps"] if step.get("id") == "list"))' "$ROOT/.github/workflows/check.yml" > "$MERGE/parts.sh"
# A stand-in for gh over a real repository, $MERGE/origin.git, that does what GitHub does for the few calls the step makes.
cat > "$MERGE/bin/gh" <<'SH'
#!/usr/bin/env bash
on() { git --git-dir "$ORIGIN" "$@"; }
method=GET; path=""; sha=""; head=""; message=""
shift
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    -f | -F) case "$2" in sha=*) sha=${2#*=} ;; head=*) head=${2#*=} ;; commit_message=*) message=${2#*=} ;; esac; shift ;;
    --jq | -H) shift ;;
    --silent) ;;
    *) path=$1 ;;
  esac
  shift
done
path=${path#repos/owner/name/}
case "$method $path" in
  "GET git/ref/heads/"*) on rev-parse --verify --quiet "refs/heads/${path#git/ref/heads/}" || { echo '{"message":"Not Found"}'; exit 1; } ;;
  "GET commits/"*) on log -1 --format=%s "${path#commits/}" ;;
  "GET compare/"*)
    range=${path#compare/}; range=${range%%\?*}
    read -r behind ahead < <(on rev-list --left-right --count "$range")
    if [ "$behind" = 0 ] && [ "$ahead" = 0 ]; then echo identical; elif [ "$behind" = 0 ]; then echo ahead; elif [ "$ahead" = 0 ]; then echo behind; else echo diverged; fi ;;
  "PATCH git/refs/heads/main")
    # Somebody else's work gets into main at that very moment, once.
    if [ -n "$RACE" ] && [ ! -e "$RACED" ]; then touch "$RACED"; on update-ref refs/heads/main "$RACE"; fi
    on merge-base --is-ancestor main "$sha" || { echo "gh: Update is not a fast forward (HTTP 422)" >&2; exit 1; }
    on update-ref refs/heads/main "$sha" ;;
  "POST merges")
    tree=$(on merge-tree --write-tree main "$head" 2> /dev/null) || { echo "gh: Merge conflict (HTTP 409)" >&2; exit 1; }
    commit=$(on -c user.name=test -c user.email=test@example.com commit-tree "$tree" -p main -p "$head" -m "$message")
    on update-ref refs/heads/main "$commit"; echo "$commit" ;;
  "DELETE git/refs/heads/"*) on update-ref -d "refs/heads/${path#git/refs/heads/}" ;;
  *) echo "Unexpected: $method $path" >&2; exit 1 ;;
esac
SH
chmod +x "$MERGE/bin/gh"
work() { git -C "$MERGE/work" -c user.name=test -c user.email=test@example.com -c advice.detachedHead=false "$@"; }
in_origin() { git --git-dir "$MERGE/origin.git" "$@"; }
# join_notes <folder>: what the shared action does to the checkout there.
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["runs"]["steps"][0]["run"])' "$ROOT/.github/actions/join-notes/action.yml" > "$MERGE/notes.sh"
join_notes() { (cd "$1" && ACTION="$ROOT/.github/actions/join-notes" bash -e "$MERGE/notes.sh"); }
# commit_file <start> <file> <content>: a commit on top of that one that changes one file, whose name it prints.
commit_file() { work switch --quiet --detach "$1" && echo "$3" > "$MERGE/work/$2" && work add --all && work commit --quiet -m "Change $2" && work rev-parse HEAD; }
# start: main at BASE, and the branch to-main/topic one commit, WORK_COMMIT, further.
start() {
  work push --quiet --force origin "$BASE:refs/heads/main" "$WORK_COMMIT:refs/heads/to-main/topic"
  rm -f "$MERGE/raced"
}
# into_main [tested] [race]: runs the step for WORK_COMMIT and prints the event it hands on, or "failed", or "left alone".
into_main() {
  : > "$MERGE/output"
  rm -rf "$MERGE/merging"
  git clone --quiet "$MERGE/origin.git" "$MERGE/merging"
  join_notes "$MERGE/merging"
  if ! (cd "$MERGE/merging" && PATH="$MERGE/bin:$PATH" ORIGIN="$MERGE/origin.git" RACE="${2:-}" RACED="$MERGE/raced" BRANCH=to-main/topic COMMIT="$WORK_COMMIT" TESTED="${1:-true}" ATTEMPTS=3 GITHUB_REPOSITORY=owner/name \
    GITHUB_OUTPUT="$MERGE/output" GITHUB_STEP_SUMMARY=/dev/null bash -e "$MERGE/merge.sh") > "$MERGE/log" 2>&1; then echo failed; return; fi
  if [ -s "$MERGE/output" ]; then sed -n 's/^event=//p' "$MERGE/output"; else echo "left alone"; fi
}
# passed: what the caller is told works now, after into_main.
passed() { sed -n 's/^passed=//p' "$MERGE/output"; }
has_branch() { in_origin rev-parse --verify --quiet refs/heads/to-main/topic > /dev/null; }
expect() { [ "$1" = "$2" ] || { echo "$3: expected \"$2\", got \"$1\""; cat "$MERGE/log"; exit 1; }; }
git init --quiet --bare --initial-branch main "$MERGE/origin.git"
git clone --quiet "$MERGE/origin.git" "$MERGE/work" 2> /dev/null
work commit --quiet --allow-empty -m "Base"
BASE=$(work rev-parse HEAD)
WORK_COMMIT=$(commit_file "$BASE" mine.txt one)
BESIDE=$(commit_file "$BASE" theirs.txt one)
CONFLICT=$(commit_file "$BASE" mine.txt two)

uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["joined"]["steps"] if step.get("id") == "join"))' "$ROOT/.github/workflows/into-main.yml" > "$MERGE/join.sh"
# joined: what the check is told of WORK_COMMIT joined with the main of now: "new=true" where that is something nobody checked yet.
joined() {
  rm -rf "$MERGE/joined"; : > "$MERGE/output"
  git clone --quiet "$MERGE/origin.git" "$MERGE/joined"
  join_notes "$MERGE/joined"
  (cd "$MERGE/joined" && COMMIT="$WORK_COMMIT" GITHUB_OUTPUT="$MERGE/output" bash -e "$MERGE/join.sh") > "$MERGE/log" 2>&1 || echo failed
  cat "$MERGE/output"
}

step "A branch is checked joined with main only where main moved on and the two can be joined"
start
expect "$(joined)" "" "Joined with the main it was made on"
work push --quiet origin "$BESIDE:refs/heads/main"
expect "$(joined)" "new=true" "Joined with newer work"
expect "$(git -C "$MERGE/joined" ls-files | tr '\n' ' ')" "mine.txt theirs.txt " "What is checked"
start
work push --quiet origin "$CONFLICT:refs/heads/main"
expect "$(joined)" "" "Joined with work on the same lines"

uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["joined"]["steps"] if step.get("id") == "check"))' "$ROOT/.github/workflows/into-main.yml" > "$MERGE/check.sh"
# An npm whose tests fail where a file named broken.txt is, or both changes are and don't fit.
mkdir -p "$MERGE/npm"
printf '%s\n' '#!/usr/bin/env bash' '[ "${!#}" != test:joined ] || { [ ! -e broken.txt ] && ! { [ -n "$CLASH" ] && [ -e mine.txt ] && [ -e theirs.txt ]; }; }' > "$MERGE/npm/npm"
chmod +x "$MERGE/npm/npm"
# check_joined [clash]: whether what "joined" has joined may go into main; with an argument, the two changes don't fit.
check_joined() { (cd "$MERGE/joined" && CLASH="${1:-}" PATH="$MERGE/npm:$PATH" bash -e "$MERGE/check.sh") > "$MERGE/log" 2>&1 && echo passed || echo failed; }

step "What fails only joined with main is held up, but not what main alone fails"
start
work push --quiet origin "$BESIDE:refs/heads/main"
joined > /dev/null
expect "$(check_joined)" "passed" "Two that fit"
joined > /dev/null
expect "$(check_joined clash)" "failed" "Two that don't fit"
work push --quiet origin "$(commit_file "$BESIDE" broken.txt one):refs/heads/main"
joined > /dev/null
expect "$(check_joined)" "passed" "Joined with a main that is broken by itself"

uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"]["conflict"]["steps"] if step.get("id") == "look"))' "$ROOT/.github/workflows/into-main.yml" > "$MERGE/look.sh"
# conflict: what is said of WORK_COMMIT and the main of now before anything is tested: nothing where the two can be joined.
conflict() {
  rm -rf "$MERGE/looked"
  git clone --quiet "$MERGE/origin.git" "$MERGE/looked"
  join_notes "$MERGE/looked"
  (cd "$MERGE/looked" && BRANCH=to-main/topic COMMIT="$WORK_COMMIT" bash -e "$MERGE/look.sh") 2> "$MERGE/log" || echo failed
}

step "A branch that conflicts with main fails before it is tested, and says in which files; any other is tested"
start
expect "$(conflict)" "" "With the main it was made on"
work push --quiet origin "$BESIDE:refs/heads/main"
expect "$(conflict)" "" "With newer work"
start
work push --quiet origin "$CONFLICT:refs/heads/main"
expect "$(conflict | sed 's/.*by hand: //' | tr '\n' ' ')" "mine.txt failed " "With work on the same lines"

step "A branch that passed is main now, commit for commit, when main hasn't moved, and is deleted"
start
expect "$(into_main)" main-passed "Its event"
expect "$(passed)" '["to-main/topic","main"]' "What works now"
expect "$(in_origin rev-parse main)" "$WORK_COMMIT" "main"
if has_branch; then echo "The branch is still there"; exit 1; fi

step "It is merged with newer work, for CI to test on main, also when that got there at the same moment"
start
work push --quiet origin "$BESIDE:refs/heads/main"
expect "$(into_main)" main-changed "Its event"
expect "$(passed)" '["to-main/topic"]' "What works now"
expect "$(in_origin rev-list --count --merges main) $(in_origin ls-tree --name-only main | tr '\n' ' ')" "1 mine.txt theirs.txt " "main's merges and files"
if has_branch; then echo "The branch is still there"; exit 1; fi
start
expect "$(into_main true "$BESIDE")" main-changed "Its event after a race"
expect "$(in_origin ls-tree --name-only main | tr '\n' ' ')" "mine.txt theirs.txt " "main's files after a race"

step "A branch that nobody tested, as it can't break the app, is merged and says nothing of main"
start
expect "$(into_main false)" "" "Its event"
expect "$(passed)" '["to-main/topic"]' "What works now"
expect "$(in_origin rev-parse main)" "$WORK_COMMIT" "main"

step "A branch that conflicts with main fails and stays, and main stays as it was"
start
work push --quiet origin "$CONFLICT:refs/heads/main"
expect "$(into_main)" failed "Its end"
expect "$(in_origin rev-parse main)" "$CONFLICT" "main"
has_branch || { echo "The branch is gone"; exit 1; }

step "A branch with a newer push is left to that push's own run"
start
work push --quiet --force origin "$BESIDE:refs/heads/to-main/topic"
expect "$(into_main)" "left alone" "Its end"
expect "$(in_origin rev-parse main)" "$BASE" "main"
has_branch || { echo "The branch is gone"; exit 1; }

step "Other branches that main holds by then work too, and no others, and all of them stay"
# branches: those on their way into main.
branches() { in_origin for-each-ref --format='%(refname:lstrip=2)' refs/heads/to-main refs/heads/dependabot | tr '\n' ' '; }
start
# One that the work above had merged, the same one after a merge of main that its fixer made, one whose change came by another way,
# one with something left to bring, and one that conflicts.
work switch --quiet --detach "$BASE"
work merge --quiet --no-ff -m "Merge main" "$WORK_COMMIT"
work push --quiet origin "$WORK_COMMIT:refs/heads/to-main/inside" "HEAD:refs/heads/to-main/inside-and-merged" "$(commit_file "$BASE" mine.txt one):refs/heads/dependabot/npm/same" \
  "$BESIDE:refs/heads/to-main/more" "$CONFLICT:refs/heads/to-main/conflict"
expect "$(into_main)" main-passed "Its event"
merged=$(passed)
: > "$MERGE/output"
(cd "$MERGE/merging" && PASSED="$merged" GITHUB_OUTPUT="$MERGE/output" GITHUB_STEP_SUMMARY=/dev/null bash -e "$MERGE/others.sh") > "$MERGE/log" 2>&1 || { cat "$MERGE/log"; exit 1; }
expect "$(branches)" "dependabot/npm/same to-main/conflict to-main/inside to-main/inside-and-merged to-main/more " "The branches left"
expect "$(passed)" '["to-main/topic","main","dependabot/npm/same","to-main/inside","to-main/inside-and-merged"]' "What works now"
expect "$(in_origin rev-parse main)" "$WORK_COMMIT" "main"
for branch in $(branches); do in_origin update-ref -d "refs/heads/$branch"; done

step "Notes are joined, one by one"
node --test "$ROOT"/.github/actions/join-notes/*.test.ts > "$MERGE/log" || { cat "$MERGE/log"; exit 1; }

step "A branch that conflicts with main only in the notes both sides added is tested, checked and merged with both"
# notes <start> <note…>: a commit on top of that one that adds these lines to the notes, whose name it prints.
notes() { work switch --quiet --detach "$1" && mkdir -p "$MERGE/work/docs" && printf '%s\n' "${@:2}" >> "$MERGE/work/docs/memory.md" && work add --all && work commit --quiet -m "Note" && work rev-parse HEAD; }
NOTED=$(notes "$BASE" "# Notes" "" "- Old")
OTHER_WORK=$WORK_COMMIT
WORK_COMMIT=$(notes "$NOTED" "- Mine")
THEIRS=$(notes "$NOTED" "- Theirs")
start
work push --quiet --force origin "$THEIRS:refs/heads/main"
expect "$(conflict)" "" "Before it is tested"
expect "$(joined)" "new=true" "Joined for the check"
expect "$(into_main)" main-changed "Its event"
expect "$(in_origin show main:docs/memory.md | tr '\n' ' ')" "# Notes  - Old - Mine - Theirs " "main's notes"
expect "$(in_origin rev-list --parents -1 main | cut -d' ' -f2-)" "$THEIRS $WORK_COMMIT" "What main was merged from"
if has_branch; then echo "The branch is still there"; exit 1; fi
work switch --quiet --detach "$NOTED"
WORK_COMMIT=$(printf '# Notes\n\n- Old, as I see it\n' > "$MERGE/work/docs/memory.md" && work commit --quiet --all -m "Change a note" && work rev-parse HEAD)
work switch --quiet --detach "$NOTED"
THEIRS=$(printf '# Notes\n\n- Old, as they see it\n' > "$MERGE/work/docs/memory.md" && work commit --quiet --all -m "Change a note" && work rev-parse HEAD)
start
work push --quiet --force origin "$THEIRS:refs/heads/main"
expect "$(conflict | sed 's/.*by hand: //' | tr '\n' ' ')" "docs/memory.md failed " "Both changed the same note"
expect "$(into_main)" failed "Merging that"
expect "$(in_origin rev-parse main)" "$THEIRS" "main"
WORK_COMMIT=$OTHER_WORK

step "The check runs nothing for a branch that changes only Markdown outside the app, and everything for any other"
mkdir -p "$MERGE/parts-bin"
# A stand-in for gh: an app in two parts, and a branch that changes the files in FILES.
cat > "$MERGE/parts-bin/gh" <<'SH'
#!/usr/bin/env bash
case "$2" in
  */contents/*) [ -z "$UNREACHED" ] || { echo "dial tcp: i/o timeout" >&2; exit 1; }; echo '{"scripts":{"check":"x","ci:one":"x","ci:two":"x"}}' ;;
  */compare/main...abc) jq -n '{files: ($ENV.FILES | split(" ") | map({filename: .}))}' ;;
  *) echo "Unexpected: gh $*" >&2; exit 1 ;;
esac
SH
chmod +x "$MERGE/parts-bin/gh"
# parts <files> [into] [app folder]: the scripts the check runs for a branch that changes those files.
parts() {
  : > "$MERGE/output"
  PATH="$MERGE/parts-bin:$PATH" FILES="$1" INTO="${2-main}" APP_DIR="${3:-app}" PACKAGE_JSON=app/package.json COMMIT=abc UNREACHED="${UNREACHED:-}" GITHUB_REPOSITORY=owner/name GITHUB_OUTPUT="$MERGE/output" bash -e "$MERGE/parts.sh" > "$MERGE/log" || return
  sed -n 's/^scripts=//p' "$MERGE/output"
}
ALL='["ci:one","ci:two"]'
expect "$(parts "README.md docs/memory.md")" "[]" "Only docs"
expect "$(parts "README.md app/README.md")" "$ALL" "Markdown of the app"
expect "$(parts "README.md scripts/x.ts")" "$ALL" "Docs and a script"
expect "$(parts "README.md" "")" "$ALL" "Docs, not on their way into a branch"
expect "$(parts "README.md" main .)" "$ALL" "Docs of an app at the root"
expect "$(parts "$(seq -f "%g.md" -s " " 300)")" "$ALL" "More files than GitHub lists"
if UNREACHED=yes parts "app/x.ts" > /dev/null 2>&1; then echo "It found no parts, and went on, where GitHub couldn't be reached"; exit 1; fi

VARIANT=patient-gh
PATIENT="$WORK_ALL/patient-gh"
mkdir -p "$PATIENT/bin"
# A stand-in for the real gh: it fails as FAILS says for as long as the file "left" holds tries, then answers with what it was told and what it read.
cat > "$PATIENT/bin/gh" <<'SH'
#!/usr/bin/env bash
left=$(cat "$LEFT"); echo $((left - 1)) > "$LEFT"
if [ "$left" -gt 0 ]; then echo "half an answer"; echo "$FAILS" >&2; exit 4; fi
echo "$*"
case "$*" in *" -") cat ;; esac
SH
chmod +x "$PATIENT/bin/gh"
# ask <tries that fail> <how> <argument…>: what the patient gh prints, its exit code, and how often it told of a new try.
ask() {
  echo "$1" > "$PATIENT/left"; : > "$PATIENT/summary"
  local status=0
  LEFT="$PATIENT/left" FAILS="$2" PATIENT_GH="$PATIENT/bin/gh" PATIENT_GH_WAITS="0 0" GITHUB_STEP_SUMMARY="$PATIENT/summary" "$ROOT/.github/actions/patient-gh/bin/gh" "${@:3}" 2> "$PATIENT/errors" || status=$?
  echo "$status $(wc -l < "$PATIENT/summary")"
}
UNREACHED='Get "https://api.github.com/x": dial tcp 192.0.2.1:443: i/o timeout'
step "gh asks again when it can't reach GitHub, with the same input, and gives its last answer alone"
expect "$(ask 0 "" api x | tr '\n' ' ')" "api x 0 0 " "At once"
expect "$(echo body | ask 2 "$UNREACHED" issue create --body-file - | tr '\n' ' ')" "issue create --body-file - body 0 2 " "At the third try"
expect "$(ask 3 "$UNREACHED" api x | tr '\n' ' ')$(cat "$PATIENT/errors")" "half an answer 4 2 $UNREACHED" "Never"
step "What GitHub refused, or what may have got there, isn't asked again"
expect "$(ask 1 "gh: Not Found (HTTP 404)" api x | tail -1)" "4 0" "Refused"
expect "$(ask 1 "read tcp 192.0.2.1:443: i/o timeout" api x | tail -1)" "4 0" "Its answer lost"
step "A job gets it once, however many of its actions ask for it"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["runs"]["steps"][0]["run"])' "$ROOT/.github/actions/patient-gh/action.yml" > "$PATIENT/run.sh"
for given in "" /usr/bin/gh; do PATIENT_GH="$given" PATH="$PATIENT/bin:$PATH" ACTION=/action GITHUB_ENV="$PATIENT/env" GITHUB_PATH="$PATIENT/path" bash -e "$PATIENT/run.sh"; done
expect "$(cat "$PATIENT/env" "$PATIENT/path" | tr '\n' ' ')" "PATIENT_GH=$PATIENT/bin/gh /action/bin " "What the job gets"

VARIANT=fetch-code
FETCH="$WORK_ALL/fetch-code"
mkdir -p "$FETCH/home"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["runs"]["steps"][0]["run"])' "$ROOT/.github/actions/fetch-code/action.yml" > "$FETCH/run.sh"
step "A fetch gives up when GitHub stops sending"
# A stand-in for GitHub that takes a request, begins an answer and never goes on.
node -e '
  const server = require("node:net").createServer((socket) => {
    socket.on("error", () => {});
    socket.once("data", () => socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/x-git-upload-pack-advertisement\r\nContent-Length: 1000\r\n\r\n001e# service"));
  });
  server.listen(0, "127.0.0.1", () => console.log(server.address().port));
' > "$FETCH/port" &
SILENT=$!
until [ -s "$FETCH/port" ]; do sleep 0.1; done
for given in "" /usr/bin/git; do HOME="$FETCH/home" SILENCE_SECONDS=2 PATIENT_GIT="$given" ACTION=/action GITHUB_ENV="$FETCH/env" GITHUB_PATH="$FETCH/path" bash -e "$FETCH/run.sh"; done
expect "$(cat "$FETCH/env" "$FETCH/path" | tr '\n' ' ')" "PATIENT_GIT=$(command -v git) /action/bin " "What the job gets, once"
status=0
HOME="$FETCH/home" NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 timeout 30 git ls-remote "http://127.0.0.1:$(cat "$FETCH/port")/x.git" > /dev/null 2> "$FETCH/errors" || status=$?
expect "$status $(grep -c "too slow" "$FETCH/errors")" "128 1" "How the fetch ends"
step "It does so too where git doesn't notice the silence, and leaves alone whatever else git is asked"
status=0
git init --quiet "$FETCH/copy"
patient_git() { NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 FETCH_SECONDS=2 PATIENT_GIT="$(command -v git)" "$ROOT/.github/actions/fetch-code/bin/git" -C "$FETCH/copy" "$@"; }
HOME="$FETCH/no-home" patient_git -c protocol.version=2 fetch --depth=1 "http://127.0.0.1:$(cat "$FETCH/port")/x.git" > /dev/null 2>&1 || status=$?
kill "$SILENT"
expect "$status" "124" "How a fetch ends that git waits for"
expect "$(patient_git symbolic-ref HEAD) $(patient_git rev-parse --verify --quiet HEAD || echo "$?")" "$(git -C "$FETCH/copy" symbolic-ref HEAD) 1" "What git answers"
step "What takes long in the shared checks fails by a limit of its own, before its job is out of time, which would count as cancelled"
expect "$(uvx --quiet --with pyyaml python -I - "$ROOT"/.github/workflows/{check,into-main}.yml <<'PY'
import sys, yaml
QUICK = ("announce@main", "join-notes@main", "patient-gh@main")
for file in sys.argv[1:]:
    for name, job in yaml.safe_load(open(file))["jobs"].items():
        steps = job.get("steps", [])
        if not any("fetch-code@" in step.get("uses", "") for step in steps): continue
        for step in steps:
            if "timeout-minutes" not in step and not step.get("uses", "").endswith(QUICK): print(name, "has no limit for", step.get("name") or step["uses"])
        if sum(step.get("timeout-minutes", 0) for step in steps) >= job["timeout-minutes"]: print(name, "is out of time before its steps are")
PY
)" "" "What has no limit"
expect "$(grep -rl "uses: actions/checkout" "$ROOT/.github" | sort | sed "s#$ROOT/##" | tr '\n' ' ')" ".github/actions/fetch-code/action.yml .github/workflows/test-template.yml " "What fetches the code by itself"

VARIANT=docs-cleanup
CLEANUP="$WORK_ALL/docs-cleanup"
mkdir -p "$CLEANUP/bin" "$CLEANUP/project/docs" "$CLEANUP/project/.claude/rules"
# docs_script <job> <step's name or id>: that step's script.
docs_script() { uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(next(step["run"] for step in yaml.safe_load(open(sys.argv[1]))["jobs"][sys.argv[2]]["steps"] if sys.argv[3] in (step.get("name"), step.get("id"))))' "$ROOT/.github/workflows/docs-cleanup.yml" "$1" "$2"; }
docs_script docs docs > "$CLEANUP/list.sh"
docs_script clean "Copy this run's part of the doc" > "$CLEANUP/take-part.sh"
docs_script clean "Which notes are still long" > "$CLEANUP/long.sh"
docs_script clean "Hand on this part of the doc, and nothing else" > "$CLEANUP/hand-on.sh"
docs_script pull-request together > "$CLEANUP/together.sh"
in_docs() { git -C "$CLEANUP/project" -c user.name=test -c user.email=test@example.com "$@"; }
long() { seq -f "$1 %g" -s " " 150; }
in_docs init --quiet --initial-branch main
for doc in "docs/a plan.md" docs/memory.md CLAUDE.md .claude/rules/rule.md .claude/README.md; do long word > "$CLEANUP/project/$doc"; done
{ echo "These rules come from the Copier template \`owner/app-template\`."; long word; } > "$CLEANUP/project/.claude/rules/shared.md"
echo "Too short to cut." > "$CLEANUP/project/docs/short.md"
echo code > "$CLEANUP/project/code.ts"
in_docs add --all && in_docs commit --quiet -m "Docs"
# A stand-in for gh: OPEN docs cleanup PRs wait, and the last successful run was of the commit LAST.
cat > "$CLEANUP/bin/gh" <<'SH2'
#!/usr/bin/env bash
case "$*" in
  *"/pulls?state=open"*) echo "$OPEN" ;;
  *"/workflows/docs-cleanup.yml/runs?status=success"*) echo "$LAST" ;;
  *) echo "Unexpected: gh $*" >&2; exit 1 ;;
esac
SH2
chmod +x "$CLEANUP/bin/gh"
# to_clean <event> <open PRs> <commit of the last run>: the docs that Claude is to go through.
to_clean() {
  : > "$CLEANUP/output"
  (cd "$CLEANUP/project" && PATH="$CLEANUP/bin:$PATH" STARTED_BY="$1" OPEN="$2" LAST="$3" GITHUB_REPOSITORY=owner/name GITHUB_WORKFLOW_REF="owner/name/.github/workflows/docs-cleanup.yml@refs/heads/main" GITHUB_OUTPUT="$CLEANUP/output" GITHUB_STEP_SUMMARY="$CLEANUP/summary" WORDS_A_RUN="${4:-4000}" bash -e "$CLEANUP/list.sh") && sed -n 's/^parts=//p' "$CLEANUP/output"
}
TO_CUT='[{"doc":".claude/rules/rule.md","part":1,"parts":1,"from":1,"to":1},{"doc":"docs/a plan.md","part":1,"parts":1,"from":1,"to":1},{"doc":"docs/memory.md","part":1,"parts":1,"from":1,"to":1}]'

step "The docs cleanup goes through every doc and rule but CLAUDE.md, rules that came from a template and the very short, when one has changed or somebody starts it"
expect "$(to_clean schedule 0 "")" "$TO_CUT" "The first run"
expect "$(to_clean schedule 0 "$(in_docs rev-parse HEAD)")" "[]" "No doc changed"
expect "$(to_clean workflow_dispatch 0 "$(in_docs rev-parse HEAD)")" "$TO_CUT" "Started by hand"
expect "$(to_clean workflow_dispatch 1 "")" "[]" "The last PR is still open"

step "A long doc is shared out in parts, each from a heading, a list item or an empty line on"
{ echo "# Notes"; echo; for entry in 1 2 3 4 5 6; do echo "- $entry $(long note)"; done; echo; echo "## More"; echo; long more; echo; } > "$CLEANUP/project/docs/memory.md"
in_docs commit --quiet --all -m "A long doc"
MEMORY="$(wc -l < "$CLEANUP/project/docs/memory.md")"
PARTS="$(to_clean workflow_dispatch 0 "" 1000 | jq -c '[.[] | select(.doc == "docs/memory.md")]')"
expect "$(jq -r 'map("\(.part)/\(.parts) \(.from)-\(.to)") | join(", ")' <<< "$PARTS")" "1/3 1-5, 2/3 6-7, 3/3 8-$MEMORY" "The parts"
ALL="$(jq -c '[{doc: "docs/a plan.md", part: 1, parts: 1, from: 1, to: 1}] + .' <<< "$PARTS")"

step "The notes that are still long after a run are named for a second one"
# still_long <doc>: what the second run is told of it.
still_long() { : > "$CLEANUP/output"; (cd "$CLEANUP/project" && CUT="$1" WORDS_A_NOTE=60 GITHUB_OUTPUT="$CLEANUP/output" bash -e "$CLEANUP/long.sh"); sed -n 's/^notes=//p' "$CLEANUP/output"; }
{ echo "# Notes"; echo; long text; echo; echo "- $(long note)"; echo "- A short one."; echo "- one $(long note)"; } > "$CLEANUP/project/notes.md"
expect "$(still_long notes.md)" "5 (300 words), 7 (301 words)" "The long notes, but no text beside them"
echo "- A short one." > "$CLEANUP/project/notes.md"
expect "$(still_long notes.md)" "" "With none that is long"
expect "$(still_long gone.md)" "" "With the doc gone"
rm "$CLEANUP/project/notes.md"

step "Of each run only its own part is kept, and the PR tells how much is left of each doc"
# clean_part <number> <answer> <what the run does to the doc>: a run for that part of ALL.
clean_part() {
  local of; of="$(jq -c ".[$1]" <<< "$ALL")"
  export DOC CUT=doc-to-cut.md PART FROM TO LAST; DOC="$(jq -r .doc <<< "$of")"; PART="$(jq .part <<< "$of")"; FROM="$(jq .from <<< "$of")"; TO="$(jq .to <<< "$of")"; LAST="$(jq '.part == .parts' <<< "$of")"
  (cd "$CLEANUP/project" && export RUNNER_TEMP="$CLEANUP" CLAUDE_OUTPUT="$2" && bash -e "$CLEANUP/take-part.sh" && bash -e -c "$3" && bash -e "$CLEANUP/hand-on.sh")
  mkdir -p "$CLEANUP/cleaned" && mv "$CLEANUP/project/cleaned" "$CLEANUP/cleaned/cleaned-doc-$1"
  in_docs reset --quiet --hard && in_docs clean --quiet -d --force
}
together() { : > "$CLEANUP/output"; (cd "$CLEANUP/project" && PARTS="$ALL" CLEANED="$CLEANUP/cleaned" RUN_URL=https://example.com/run RUNNER_TEMP="$CLEANUP" GITHUB_OUTPUT="$CLEANUP/output" GITHUB_STEP_SUMMARY="$CLEANUP/summary" bash -e "$CLEANUP/together.sh"); }
NOTHING='{"removed":"","flagged":[]}'
for run in 0 1 2 3; do clean_part "$run" "$NOTHING" true; done
together
expect "$(cat "$CLEANUP/output")" "changed=false" "With nothing cut"
in_docs reset --quiet --hard; rm -r "$CLEANUP/cleaned"
clean_part 0 '{"removed":"What the code says.","flagged":["The rules are long."]}' 'echo "The reason alone." > "$CUT"; echo changed > code.ts; rm docs/memory.md'
clean_part 1 '{"removed":"Old notes.","flagged":[]}' 'printf "# Notes\n\n- one" > "$CUT"'
clean_part 3 "" 'rm "$CUT"'
together
expect "$(cat "$CLEANUP/output") $(in_docs diff --cached --name-only | tr '\n' ' ')" "changed=true docs/a plan.md docs/memory.md " "What is changed"
expect "$(cat "$CLEANUP/project/docs/memory.md"; echo end)" "$(printf '# Notes\n\n- one\n'; in_docs show HEAD:docs/memory.md | sed -n '6,$p'; echo end)" "The doc put together, the part whose run failed as it was"
for told in '| `docs/a plan.md` | 300 | 3 |' '- `docs/a plan.md`: What the code says.' '- `docs/a plan.md`: The rules are long.' '- `docs/memory.md`: Old notes.' '- `docs/memory.md`: Claude gave no answer about this doc.' '- `docs/memory.md`, part 2 of 3'; do
  grep -qxF -e "$told" "$CLEANUP/pr-body.md" || { echo "The PR doesn't say: $told"; cat "$CLEANUP/pr-body.md"; exit 1; }
done

VARIANT=announce
ANNOUNCE="$WORK_ALL/announce"
mkdir -p "$ANNOUNCE/bin"
uvx --quiet --with pyyaml python -I -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["runs"]["steps"][-1]["run"])' "$ROOT/.github/actions/announce/action.yml" > "$ANNOUNCE/run.sh"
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
  PATH="$ANNOUNCE/bin:$PATH" TITLE="$1" SENT="$ANNOUNCE/sent" EVENT=main-changed COMMIT="" BRANCH="" RUN="" GITHUB_REPOSITORY=owner/name GITHUB_STEP_SUMMARY=/dev/null bash -e "$ANNOUNCE/run.sh" > /dev/null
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
