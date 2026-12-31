#!/usr/bin/env bash
#
# board.sh — the one way to create and change roadmap work.
#
# The roadmap board is the plan. Every open issue in the public repos sits on
# it with a Status, a Phase and an Area, and the board's Phase field is the
# source of truth that the `phase:N` labels (read by the docs status page)
# follow. Creating issues through this script keeps that true in one step.
#
# usage (through make, from this repo):
#   make board:add repo=<repo> title="..." phase=<1|2|3|later> area=<Area>
#                  [body="..." | body_file=<path>] [parent=<repo#N>]
#                  [status=<Todo|In Progress|...>]
#   make board:set ref=<repo#N> [status=..] [phase=..] [area=..]
#                  [parent=<repo#N>]
#   make board:sync     make the phase:N labels match the Phase field
#   make board:audit    list orphans and drift (REPORT=1 updates the pinned
#                       "Board health" issue)
#   make labels:sync    create or update the shared labels in every repo
#
# Arguments come as key=value pairs or as environment variables of the same
# name. Needs `gh` signed in with the `project` and `repo` scopes (in Actions,
# GH_TOKEN=BOARD_TOKEN) and `jq`.
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=board.config.sh
. "$HERE/board.config.sh"

repo="${repo:-}" title="${title:-}" body="${body:-}" body_file="${body_file:-}"
phase="${phase:-}" area="${area:-}" parent="${parent:-}" status="${status:-}"
ref="${ref:-}"

die() {
	echo "error: $*" >&2
	exit 1
}

parse_args() {
	local pair key
	for pair in "$@"; do
		case "$pair" in
		*=*) key="${pair%%=*}" ;;
		*) die "expected key=value, got '$pair'" ;;
		esac
		case "$key" in
		repo | title | body | body_file | phase | area | parent | status | ref)
			printf -v "$key" '%s' "${pair#*=}"
			;;
		*) die "unknown argument '$key'" ;;
		esac
	done
}

gql() {
	local query="$1"
	shift
	gh api graphql -f query="$query" "$@"
}

in_scope() {
	case " $REPOS " in
	*" $1 "*) return 0 ;;
	*) return 1 ;;
	esac
}

# "app#20" or "open-aiq/app#20" -> repo and number.
ref_repo() {
	local left="${1%%#*}"
	echo "${left##*/}"
}
ref_number() {
	local number="${1##*#}"
	case "$number" in
	'' | *[!0-9]*) die "'$1' isn't a reference like app#20" ;;
	esac
	echo "$number"
}

# ---------------------------------------------------------------- the board

BOARD_JSON=""
PROJECT_ID=""

# A token without Projects access gets an empty board back, not an error, so
# check there is one. Otherwise sync would pass without doing anything.
need_board() {
	jq -e "$1" >/dev/null 2>&1 <<<"$2" ||
		die "can't read the board: GH_TOKEN (BOARD_TOKEN in Actions) needs Projects read and write on $ORG"
}

load_board() {
	BOARD_JSON="$(gql 'query($org: String!, $num: Int!) {
		organization(login: $org) { projectV2(number: $num) {
			id
			fields(first: 50) { nodes { ... on ProjectV2SingleSelectField {
				id name options { id name } } } }
		} } }' -f org="$ORG" -F num="$PROJECT_NUMBER" \
		--jq '.data.organization.projectV2')"
	need_board '.id' "$BOARD_JSON"
	PROJECT_ID="$(jq -r '.id' <<<"$BOARD_JSON")"
}

field_id() {
	jq -r --arg f "$1" '.fields.nodes[] | select(.name == $f) | .id' \
		<<<"$BOARD_JSON"
}

# Option id for a wanted value: exact name (any case), or the number a
# phase starts with ("2" -> "2 Ready for makers").
option_id() {
	local found
	found="$(jq -r --arg f "$1" --arg w "$2" '
		.fields.nodes[] | select(.name == $f) | .options[]
		| select((.name | ascii_downcase) == ($w | ascii_downcase)
			or (.name | startswith($w + " ")))
		| .id' <<<"$BOARD_JSON" | head -n 1)"
	if [ -z "$found" ]; then
		die "$1 has no option '$2'. Choose from: $(jq -r --arg f "$1" \
			'[.fields.nodes[] | select(.name == $f) | .options[].name]
			| join(", ")' <<<"$BOARD_JSON")"
	fi
	echo "$found"
}

option_name() {
	jq -r --arg f "$1" --arg o "$2" '.fields.nodes[] | select(.name == $f)
		| .options[] | select(.id == $o) | .name' <<<"$BOARD_JSON"
}

# The label a Phase option maps to: "2 Ready for makers" -> phase:2,
# "Later" -> phase:later, no phase -> nothing.
phase_label() {
	case "$1" in
	'') echo "" ;;
	[0-9]*) echo "phase:${1%% *}" ;;
	*) echo "phase:$(tr '[:upper:]' '[:lower:]' <<<"$1")" ;;
	esac
}

# Adds an issue (by node id) to the board and prints the item id. Adding an
# issue that is already there returns its existing item.
add_item() {
	gql 'mutation($p: ID!, $c: ID!) {
		addProjectV2ItemById(input: {projectId: $p, contentId: $c}) {
			item { id } } }' -f p="$PROJECT_ID" -f c="$1" \
		--jq '.data.addProjectV2ItemById.item.id'
}

set_option() {
	gql 'mutation($p: ID!, $i: ID!, $f: ID!, $o: String!) {
		updateProjectV2ItemFieldValue(input: {projectId: $p, itemId: $i,
			fieldId: $f, value: {singleSelectOptionId: $o}}) {
			projectV2Item { id } } }' \
		-f p="$PROJECT_ID" -f i="$1" -f f="$(field_id "$2")" -f o="$3" \
		>/dev/null
}

item_status() {
	gql 'query($i: ID!, $n: String!) { node(id: $i) { ... on ProjectV2Item {
		fieldValueByName(name: $n) {
			... on ProjectV2ItemFieldSingleSelectValue { name } } } } }' \
		-f i="$1" -f n="$STATUS_FIELD" \
		--jq '.data.node.fieldValueByName.name // ""'
}

# The board's "Item added to project" workflow puts new items in Triage a
# moment after they're added, so set the status, then check it held.
set_status() {
	local item="$1" option="$2" wanted tries=0
	wanted="$(option_name "$STATUS_FIELD" "$option")"
	set_option "$item" "$STATUS_FIELD" "$option"
	while [ "$tries" -lt 4 ]; do
		sleep 3
		[ "$(item_status "$item")" = "$wanted" ] && return 0
		set_option "$item" "$STATUS_FIELD" "$option"
		tries=$((tries + 1))
	done
}

# Every issue on the board as one JSON object per line.
board_items() {
	local page after="" args
	while :; do
		args=(-f org="$ORG" -F num="$PROJECT_NUMBER")
		[ -n "$after" ] && args+=(-f after="$after")
		page="$(gql 'query($org: String!, $num: Int!, $after: String) {
			organization(login: $org) { projectV2(number: $num) {
				items(first: 100, after: $after) {
					pageInfo { hasNextPage endCursor }
					nodes {
						id
						status: fieldValueByName(name: "'"$STATUS_FIELD"'") {
							... on ProjectV2ItemFieldSingleSelectValue { name } }
						phase: fieldValueByName(name: "'"$PHASE_FIELD"'") {
							... on ProjectV2ItemFieldSingleSelectValue { name } }
						area: fieldValueByName(name: "'"$AREA_FIELD"'") {
							... on ProjectV2ItemFieldSingleSelectValue { name } }
						content { ... on Issue {
							number title url state createdAt
							repository { name owner { login } }
							labels(first: 50) { nodes { name } } } }
					} } } } }' "${args[@]}")"
		need_board '.data.organization.projectV2' "$page"
		jq -c '.data.organization.projectV2.items.nodes[]
			| select(.content.number != null)
			| {item: .id, status: (.status.name // ""),
				phase: (.phase.name // ""), area: (.area.name // ""),
				owner: .content.repository.owner.login,
				repo: .content.repository.name, number: .content.number,
				title: .content.title, url: .content.url,
				state: .content.state, created: .content.createdAt,
				labels: [.content.labels.nodes[].name]}' <<<"$page"
		[ "$(jq -r '.data.organization.projectV2.items.pageInfo.hasNextPage' \
			<<<"$page")" = true ] || break
		after="$(jq -r '.data.organization.projectV2.items.pageInfo.endCursor' \
			<<<"$page")"
	done
}

# ---------------------------------------------------------------- issues

# Prints "<node id> <database id>" for repo and number, or fails.
issue_ids() {
	gh api "repos/$ORG/$1/issues/$2" --jq '"\(.node_id) \(.id)"' 2>/dev/null ||
		die "$ORG/$1#$2 doesn't exist"
}

# Makes the issue's phase:* labels exactly the wanted one (or none). Prints
# what changed, if anything.
fix_phase_labels() {
	local repo="$1" number="$2" wanted="$3" current="$4" label changes=""
	for label in $current; do
		case "$label" in
		phase:*)
			if [ "$label" != "$wanted" ]; then
				gh api --method DELETE \
					"repos/$ORG/$repo/issues/$number/labels/${label/:/%3A}" \
					>/dev/null
				changes="$changes -$label"
			fi
			;;
		esac
	done
	if [ -n "$wanted" ] && ! grep -qx -- "$wanted" <<<"$(tr ' ' '\n' <<<"$current")"; then
		gh api --method POST "repos/$ORG/$repo/issues/$number/labels" \
			-f "labels[]=$wanted" >/dev/null
		changes="$changes +$wanted"
	fi
	[ -z "$changes" ] || echo "$repo#$number:$changes"
}

set_parent() {
	local child_id="$1" parent_ref="$2" prepo pnumber
	prepo="$(ref_repo "$parent_ref")"
	pnumber="$(ref_number "$parent_ref")"
	gh api --method POST "repos/$ORG/$prepo/issues/$pnumber/sub_issues" \
		-F sub_issue_id="$child_id" -F replace_parent=true >/dev/null
}

# ---------------------------------------------------------------- commands

cmd_add() {
	[ -n "$repo" ] || die "repo= is required (one of: $REPOS)"
	[ -n "$title" ] || die "title= is required"
	[ -n "$phase" ] || die "phase= is required (1, 2, 3 or later)"
	[ -n "$area" ] || die "area= is required"
	in_scope "$repo" || die "repo '$repo' isn't on the board (use: $REPOS)"
	[ -z "$body_file" ] || body="$(cat "$body_file")"

	load_board
	local phase_opt area_opt status_opt label url number ids item
	phase_opt="$(option_id "$PHASE_FIELD" "$phase")"
	area_opt="$(option_id "$AREA_FIELD" "$area")"
	status_opt="$(option_id "$STATUS_FIELD" "${status:-Todo}")"
	label="$(phase_label "$(option_name "$PHASE_FIELD" "$phase_opt")")"
	if [ -n "$parent" ]; then
		issue_ids "$(ref_repo "$parent")" "$(ref_number "$parent")" >/dev/null
	fi

	url="$(gh issue create --repo "$ORG/$repo" --title "$title" \
		--body "$body" --label "$label")"
	number="${url##*/}"
	ids="$(issue_ids "$repo" "$number")"
	item="$(add_item "${ids% *}")"
	set_option "$item" "$PHASE_FIELD" "$phase_opt"
	set_option "$item" "$AREA_FIELD" "$area_opt"
	set_status "$item" "$status_opt"
	[ -z "$parent" ] || set_parent "${ids#* }" "$parent"

	echo "$url"
	echo "  on the board: $(option_name "$STATUS_FIELD" "$status_opt")" \
		"· $(option_name "$PHASE_FIELD" "$phase_opt")" \
		"· $(option_name "$AREA_FIELD" "$area_opt")" \
		"${parent:+· under $parent}"
}

cmd_set() {
	[ -n "$ref" ] || die "ref= is required, like ref=device#25"
	[ -n "$status$phase$area$parent" ] ||
		die "nothing to set: give status=, phase=, area= or parent="
	local srepo snumber ids item phase_opt labels
	srepo="$(ref_repo "$ref")"
	snumber="$(ref_number "$ref")"
	in_scope "$srepo" || die "repo '$srepo' isn't on the board (use: $REPOS)"
	ids="$(issue_ids "$srepo" "$snumber")"

	load_board
	item="$(add_item "${ids% *}")"
	if [ -n "$phase" ]; then
		phase_opt="$(option_id "$PHASE_FIELD" "$phase")"
		set_option "$item" "$PHASE_FIELD" "$phase_opt"
		labels="$(gh api "repos/$ORG/$srepo/issues/$snumber" \
			--jq '[.labels[].name] | join(" ")')"
		fix_phase_labels "$srepo" "$snumber" \
			"$(phase_label "$(option_name "$PHASE_FIELD" "$phase_opt")")" \
			"$labels"
	fi
	[ -z "$area" ] || set_option "$item" "$AREA_FIELD" \
		"$(option_id "$AREA_FIELD" "$area")"
	[ -z "$status" ] || set_status "$item" \
		"$(option_id "$STATUS_FIELD" "$status")"
	[ -z "$parent" ] || set_parent "${ids#* }" "$parent"
	echo "$ORG/$srepo#$snumber updated"
}

cmd_sync() {
	local items row srepo number wanted current changed=0 line
	items="$(board_items)"
	while IFS= read -r row; do
		[ "$(jq -r '.owner' <<<"$row")" = "$ORG" ] || continue
		srepo="$(jq -r '.repo' <<<"$row")"
		in_scope "$srepo" || continue
		number="$(jq -r '.number' <<<"$row")"
		wanted="$(phase_label "$(jq -r '.phase' <<<"$row")")"
		current="$(jq -r '.labels | join(" ")' <<<"$row")"
		line="$(fix_phase_labels "$srepo" "$number" "$wanted" "$current")"
		if [ -n "$line" ]; then
			echo "$line"
			changed=$((changed + 1))
		fi
	done <<<"$items"
	echo "Phase labels in step with the board ($changed issue(s) changed)."
}

# Markdown report of everything that isn't where it should be.
audit_report() {
	local items on_board srepo orphans missing drift closed stale total
	items="$(board_items | jq -c --arg org "$ORG" --arg repos " $REPOS " '
		.repo as $r
		| select(.owner == $org and ($repos | contains(" " + $r + " ")))')" || return 1
	on_board="$(jq -r '"\(.repo)#\(.number)"' <<<"$items")"

	orphans=""
	for srepo in $REPOS; do
		while IFS=$'\t' read -r number issue_title url; do
			[ -n "$number" ] || continue
			grep -qx -- "$srepo#$number" <<<"$on_board" ||
				orphans="$orphans- [$srepo#$number]($url) $issue_title"$'\n'
		done < <(gh issue list --repo "$ORG/$srepo" --state open --limit 1000 \
			--json number,title,url,labels --jq \
			'.[] | select([.labels[].name] | index("'"$HEALTH_LABEL"'") | not)
			| [.number, .title, .url] | @tsv' 2>/dev/null || true)
	done

	missing="$(jq -r --arg t "$TRIAGE_STATUS" '
		select(.state == "OPEN" and .status != $t
			and (.status == "" or .phase == "" or .area == ""))
		| "- [\(.repo)#\(.number)](\(.url)) \(.title) — missing "
			+ ([(if .status == "" then "Status" else empty end),
				(if .phase == "" then "Phase" else empty end),
				(if .area == "" then "Area" else empty end)] | join(", "))' \
		<<<"$items")"

	drift="$(jq -r '
		(if .phase == "" then null
			elif (.phase | test("^[0-9]")) then "phase:" + (.phase | split(" ")[0])
			else "phase:" + (.phase | ascii_downcase) end) as $want
		| [.labels[] | select(startswith("phase:"))] as $have
		| select($have != (if $want then [$want] else [] end))
		| "- [\(.repo)#\(.number)](\(.url)) \(.title) — board says "
			+ (.phase | if . == "" then "no phase" else . end)
			+ ", labels say " + ($have | if length == 0 then "none"
				else join(", ") end)' <<<"$items")"

	closed="$(jq -r --arg d "$DONE_STATUS" '
		select(.state == "CLOSED" and .status != $d)
		| "- [\(.repo)#\(.number)](\(.url)) \(.title) — closed, but \(
			if .status == "" then "no status" else .status end)"' <<<"$items")"

	stale="$(jq -r --arg t "$TRIAGE_STATUS" --argjson days "$TRIAGE_DAYS" '
		select(.state == "OPEN" and .status == $t
			and (.created | fromdateiso8601) < (now - $days * 86400))
		| "- [\(.repo)#\(.number)](\(.url)) \(.title) — since \(
			.created[:10])"' <<<"$items")"

	total=0
	for section in "$orphans" "$missing" "$drift" "$closed" "$stale"; do
		[ -z "$section" ] || total=$((total + $(grep -c '^- ' <<<"$section")))
	done

	echo "# $HEALTH_TITLE"
	echo
	echo "Checked $(date -u '+%Y-%m-%d %H:%M UTC') against the" \
		"[roadmap board]($BOARD_URL)."
	echo
	if [ "$total" -eq 0 ]; then
		echo "Everything's on the board, with a phase and an area. Nothing to do."
	else
		echo "$total thing(s) to tidy. \`make board:set\` in open-aiq/.github" \
			"fixes most of them, and \`make board:sync\` fixes labels."
	fi
	section_out "Not on the board" "$orphans"
	section_out "Missing a status, phase or area" "$missing"
	section_out "Labels out of step with the Phase field" "$drift"
	section_out "Closed but not Done" "$closed"
	section_out "Waiting in Triage for more than $TRIAGE_DAYS days" "$stale"
}

section_out() {
	[ -n "$2" ] || return 0
	echo
	echo "## $1"
	echo
	printf '%s\n' "$2" | sed '/^$/d'
}

cmd_audit() {
	local report number
	report="$(audit_report)"
	echo "$report"
	[ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "$report" >>"$GITHUB_STEP_SUMMARY"
	[ "${REPORT:-0}" = 1 ] || return 0

	number="$(gh issue list --repo "$ORG/$HEALTH_REPO" --state open \
		--label "$HEALTH_LABEL" --json number --jq '.[0].number // empty')"
	if [ -n "$number" ]; then
		gh issue edit "$number" --repo "$ORG/$HEALTH_REPO" \
			--body "$report" >/dev/null
	else
		gh issue create --repo "$ORG/$HEALTH_REPO" --title "$HEALTH_TITLE" \
			--label "$HEALTH_LABEL" --body "$report" >/dev/null
		number="$(gh issue list --repo "$ORG/$HEALTH_REPO" --state open \
			--label "$HEALTH_LABEL" --json number --jq '.[0].number')"
		gh issue pin "$number" --repo "$ORG/$HEALTH_REPO" >/dev/null
	fi
	echo
	echo "Updated $ORG/$HEALTH_REPO#$number"
}

cmd_labels() {
	local srepo name color text
	for srepo in $REPOS; do
		while IFS='|' read -r name color text; do
			gh label create "$name" --repo "$ORG/$srepo" --color "$color" \
				--description "$text" --force >/dev/null
		done <<<"$LABELS"
		echo "$srepo: labels in place"
	done
	gh label create "$HEALTH_LABEL" --repo "$ORG/$HEALTH_REPO" \
		--color C9C2B8 --description "The daily board audit report" \
		--force >/dev/null
}

command="${1:-}"
[ $# -eq 0 ] || shift
parse_args "$@"
case "$command" in
add) cmd_add ;;
set) cmd_set ;;
sync) cmd_sync ;;
audit) cmd_audit ;;
labels) cmd_labels ;;
*) die "usage: board.sh add|set|sync|audit|labels [key=value ...]" ;;
esac
