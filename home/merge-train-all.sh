#!/usr/bin/env bash
# Run the merge train over the finished viewport Kanban branches.
#
# There is no peer sync any more: a worker on another host publishes its
# finished branch to origin as refs/heads/wt/<task-id>, and merge-train.sh
# mirrors those into refs/wtremote/* on every run (see the "Branch transport"
# note there). Ssh between the merge host and the on-demand compute host is
# therefore not part of landing work.
set -uo pipefail

exec hermes-merge-train-core "$@"
