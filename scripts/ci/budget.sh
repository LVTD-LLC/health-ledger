#!/usr/bin/env bash
# Fails a job that took longer than its budget, so CI cannot get slow quietly.
#
#   budget.sh <seconds> [enforce]
#
# Time is counted from the moment the runner started the job, so service
# containers and setup count too. Pass `enforce=false` when the job compiled
# without its build cache (a Rust release, a dependency update): that run is
# slow for a known reason and is reported instead of failed.
set -euo pipefail
budget=$1
# An explicit empty second argument (no cache step output at all) is not "true".
enforce=${2-true}

# The runner starts one Runner.Worker process per job.
elapsed=$(ps -o etimes= -C Runner.Worker 2>/dev/null | sort -n | tail -1 | tr -d ' ' || true)
if [[ -z $elapsed ]]; then
  : "${CI_JOB_STARTED:?not on a runner: set CI_JOB_STARTED to the job start (epoch seconds)}"
  elapsed=$(($(date +%s) - CI_JOB_STARTED))
fi

echo "job time ${elapsed}s, budget ${budget}s"
if ((elapsed > budget)); then
  if [[ $enforce == true ]]; then
    echo "::error title=Over budget::${GITHUB_JOB:-job} took ${elapsed}s; its budget is ${budget}s. Find what got slower: do not raise the budget to make this pass."
    exit 1
  fi
  echo "::warning title=Over budget (not enforced)::${GITHUB_JOB:-job} took ${elapsed}s against ${budget}s without an exact build cache."
fi
