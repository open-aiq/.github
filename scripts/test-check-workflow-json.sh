#!/usr/bin/env bash
# Tests check-workflow-json.sh: each snippet must pass or be refused.
set -euo pipefail

check="$(dirname "$0")/check-workflow-json.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=0

expect() {
	local want="$1" name="$2" got=pass
	cat >"$work/case.yml"
	bash "$check" "$work/case.yml" >/dev/null 2>&1 || got=refuse
	[ "$got" = "$want" ] && return
	echo "FAIL $name: wanted $want, got $got" >&2
	failed=1
}

expect pass "jq piped into gh api" <<'EOF'
run: |
  jq -n --arg sha "$GITHUB_SHA" \
    '{event_type: "code-push", client_payload: {sha: $sha}}' |
    gh api "repos/$OWNER/docs/dispatches" --input -
EOF
expect pass "reading with --jq" <<'EOF'
run: user_id="$(gh api "/users/$SLUG%5Bbot%5D" --jq '.id | tostring')"
EOF
expect pass "delete without a body" <<'EOF'
run: gh api -X DELETE "repos/a/b/git/refs/heads/x" >/dev/null 2>&1 || true
EOF
expect pass "curl download with -f" <<'EOF'
run: curl -fsSL "$url" -o "$work/file"
EOF
expect pass "curl with a body file" <<'EOF'
run: |
  curl --request POST "$api" \
    --data @"$work/body.json"
EOF
expect pass "a commented example" <<'EOF'
# gh api x --raw-field a=b
EOF
expect refuse "raw-field on a continued line" <<'EOF'
run: |
  gh api "repos/$OWNER/docs/dispatches" \
    --raw-field event_type=code-push
EOF
expect refuse "short -f after a jq filter with a pipe" <<'EOF'
run: gh api x --jq '.a | .b' -f a=b
EOF
expect refuse "short -F" <<'EOF'
run: gh api x -F a=b
EOF
expect refuse "folded run block" <<'EOF'
run: >-
  gh api x
  --field a=b
EOF
expect refuse "here-string body" <<'EOF'
run: |
  gh api x \
    --input - <<< "{\"sha\":\"$GITHUB_SHA\"}"
EOF
expect refuse "echo piped into gh api" <<'EOF'
run: echo "{\"sha\":\"$GITHUB_SHA\"}" | gh api x --input -
EOF
expect refuse "body from a file" <<'EOF'
run: gh api x --input body.json
EOF
expect refuse "curl -d" <<'EOF'
run: curl -X POST -d "{\"a\":\"b\"}" "$url"
EOF
expect refuse "curl --data in single quotes" <<'EOF'
run: curl --data '{"a":"b"}' "$url"
EOF
expect refuse "curl --data with a variable" <<'EOF'
run: curl --data "$body" "$url"
EOF

[ "$failed" = 0 ] && echo "check-workflow-json.sh: every case behaves."
exit "$failed"
