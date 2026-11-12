#!/bin/sh
set -eu
amcp_executable=${AMCP_EXECUTABLE:-"$(dirname "$0")/../.build/debug/amcp"}
# live-smoke discards titles, identifiers and content before printing its summary.
"$amcp_executable" doctor "$@"
"$amcp_executable" live-smoke "$@"
