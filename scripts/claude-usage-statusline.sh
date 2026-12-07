#!/bin/sh
# Claude Code statusLine hook. Argument: an absolute, per-account output path.
set -eu
case "${1:-}" in /*) ;; *) exit 2 ;; esac
umask 077
target=$1
mkdir -p "$(dirname "$target")"
temp=$(mktemp "$target.XXXXXX")
trap 'rm -f "$temp"' EXIT
jq -ce '
    .rate_limits
    | objects
    | with_entries(
        select(.key == "five_hour" or .key == "seven_day" or .key == "spend_limit")
        | .value |= with_entries(select(.key == "used_percentage" or .key == "resets_at" or
                                         .key == "used_usd" or .key == "limit_usd")))
    | select(length > 0)
    | {rate_limits: .}
' > "$temp" || exit 0
mv -f "$temp" "$target"
printf '%s\n' 'Scrim · usage synced'
