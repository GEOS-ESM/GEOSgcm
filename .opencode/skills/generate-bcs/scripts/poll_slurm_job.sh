#!/bin/bash
#
# poll_slurm_job.sh <jobid> [poll_interval_seconds]
#
# Polls a SLURM job internally and only exits once it reaches a terminal
# state, printing a final summary. Intended to be run as a SINGLE
# backgrounded shell tool call (background: true, with a generous timeout --
# see SKILL.md "Monitoring jobs without polling the user") so the harness's
# own background-completion notification does the "is it done yet" work,
# instead of the agent (or user) repeatedly calling squeue/sacct by hand.
#
# Exit code: 0 if COMPLETED, 1 for any other terminal state, 2 if the job
# was never found.

set -u

JOBID="${1:?usage: poll_slurm_job.sh <jobid> [poll_interval_seconds]}"
INTERVAL="${2:-300}"   # default: check every 5 minutes

TERMINAL_STATES="COMPLETED|FAILED|CANCELLED|TIMEOUT|OUT_OF_MEMORY|NODE_FAIL|PREEMPTED|BOOT_FAIL|DEADLINE"

echo "Polling job ${JOBID} every ${INTERVAL}s until it reaches a terminal state..."

while true; do
  STATE_LINE=$(sacct -j "${JOBID}" --format=State --noheader -X 2>/dev/null | head -1 | tr -d ' ')

  if [ -z "${STATE_LINE}" ]; then
    echo "WARNING: sacct returned no record for job ${JOBID} yet (may not be registered); retrying..."
  elif echo "${STATE_LINE}" | grep -Eq "^(${TERMINAL_STATES})"; then
    echo "-----------------------------------------------------------"
    echo "Job ${JOBID} reached terminal state: ${STATE_LINE}"
    echo "-----------------------------------------------------------"
    sacct -j "${JOBID}" --format=JobID,JobName,State,ExitCode,Start,End,Elapsed
    if [ "${STATE_LINE}" = "COMPLETED" ]; then
      echo
      echo "NOTE: COMPLETED means the SLURM job script exited 0 -- it does NOT"
      echo "guarantee the BCS/TOPO output is actually complete or correct. The"
      echo "generated csh scripts don't check every command's exit status, so"
      echo "always inspect the actual output files next (see SKILL.md)."
      exit 0
    else
      exit 1
    fi
  fi

  sleep "${INTERVAL}"
done
