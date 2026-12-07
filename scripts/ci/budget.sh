#!/usr/bin/env bash
# Fails a job whose own work took longer than its budget, so CI cannot get
# slow quietly.
#
#   budget.sh <seconds> [enforce]
#
# The budget covers the time since the `Start the clock` step: compiling and
# running, the part a change to this repository can make slower. Setup before
# it (service containers, toolchain download, cache restore) is printed and
# warned about over 15s but never fails the job: it varies with the runner
# fleet, and a check that fails for reasons outside the commit teaches people
# to re-run it.
#
# Pass `enforce=false` when the job compiled without an exact build cache hit
# (a Rust release, a dependency update): that run is slow for a known reason
# and is reported instead of failed.
set -euo pipefail
budget=$1
# An explicit empty second argument (no cache step output at all) is not "true".
enforce=${2-true}
: "${CI_WORK_STARTED:?run the 'Start the clock' step first (epoch seconds)}"

now=$(date +%s)
work=$((now - CI_WORK_STARTED))
# The runner starts one Runner.Worker process per job.
total=$(ps -o etimes= -C Runner.Worker 2>/dev/null | sort -n | tail -1 | tr -d ' ' || true)
setup=$((${total:-$work} - work))

echo "setup ${setup}s, work ${work}s (budget ${budget}s)"
if ((setup > 15)); then
  echo "::warning title=Slow setup::${GITHUB_JOB:-job} spent ${setup}s before its first command; the target is 15s."
fi
if ((work > budget)); then
  if [[ $enforce == true ]]; then
    echo "::error title=Over budget::${GITHUB_JOB:-job} worked for ${work}s; its budget is ${budget}s. Find what got slower: do not raise the budget to make this pass."
    exit 1
  fi
  echo "::warning title=Over budget (not enforced)::${GITHUB_JOB:-job} worked for ${work}s against ${budget}s without an exact build cache."
fi
