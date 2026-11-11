#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
fixture_directory="$(pwd)/Fixtures/synthetic"
audit_directory=$(mktemp -d "${TMPDIR:-/tmp}/amcp-smoke.XXXXXX")
trap 'rm -rf "$audit_directory"' EXIT HUP INT TERM
cat <<'JSONRPC' | AMCP_DATA_DIR="$audit_directory" AMCP_MESSAGES_DB="$fixture_directory/chat.db" AMCP_NOTES_DB="$fixture_directory/NoteStore.sqlite" .build/debug/amcp serve --stdio
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
JSONRPC
