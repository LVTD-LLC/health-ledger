#!/usr/bin/env bash
# Decides whether a pull request can reach a test suite.
#
#   select.sh rust|worker        prints the decision and why;
#                                writes run=true|false to $GITHUB_OUTPUT
#
# This only narrows pull request feedback. Every other event (the merge queue,
# main, the daily run, a manual run) runs everything, so nothing reaches main
# on a narrowed result.
#
# A suite is skipped only when every changed file is on the short list of
# paths known to reach no test in it. A path nobody has classified reruns
# everything: forgetting to list a new directory costs time, never coverage.
set -euo pipefail
suite=${1:?usage: select.sh rust|worker}
cd "$(dirname "$0")/../.."

decide() {
  echo "$suite: $1 ($2)"
  if [[ -n ${GITHUB_OUTPUT:-} ]]; then
    echo "run=$([[ $1 == run ]] && echo true || echo false)" >> "$GITHUB_OUTPUT"
  fi
  exit 0
}

[[ ${GITHUB_EVENT_NAME:-} == pull_request ]] || decide run "full suite outside pull requests"

# A pull request is checked out as its merge commit: the first parent is the base.
changed=$(git diff --name-only HEAD^1 HEAD 2>/dev/null) || decide run "cannot read the diff"
[[ -n $changed ]] || decide run "empty diff"

while IFS= read -r path; do
  case $path in
    # Reaches no test in either suite. Android has no CI of its own; fuzz/ is
    # a separate workspace owned by the manual Audit workflow.
    android/* | docs/* | deploy/* | fuzz/* | \
      README.md | AGENTS.md | CLAUDE.md | LICENSE.md | \
      Dockerfile | .dockerignore | docker-compose.yml | compose.selfhost.yaml | \
      .env.example | .gitignore | .gitattributes | .shiprust.toml | .github/dependabot.yml)
      ;;
    # Python and Go, with their own tests.
    app/worker/*)
      [[ $suite == worker ]] && decide run "$path"
      ;;
    # Rust sources, plus everything the build embeds or the tests read:
    # templates, assets, Markdown content, checked SQL metadata.
    app/* | crates/* | .sqlx/*)
      [[ $suite == rust ]] && decide run "$path"
      ;;
    # Inputs that rerun everything: the pipeline itself, the dependency graph,
    # the toolchain and lint configuration, the schema both suites load, and
    # any path not listed above.
    *)
      decide run "$path reruns everything"
      ;;
  esac
done <<< "$changed"

decide skip "no changed file reaches this suite"
