# Settings for scripts/board.sh. Field and option IDs are looked up by name
# at runtime, so renaming an option on the board needs no change here.

ORG="open-aiq"
PROJECT_NUMBER=1
BOARD_URL="https://github.com/orgs/$ORG/projects/$PROJECT_NUMBER"

# Public repositories whose issues belong on the board. `analysis` is private
# and stays off it.
REPOS="app backend device docs frontend hardware .github"

# Board field names.
STATUS_FIELD="Status"
PHASE_FIELD="Phase"
AREA_FIELD="Area"
TRIAGE_STATUS="Triage"
DONE_STATUS="Done"

# A Triage item older than this many days shows up in the audit.
TRIAGE_DAYS=14

# The audit report lives in one pinned issue here, which the audit and the
# add-to-board workflow skip.
HEALTH_REPO=".github"
HEALTH_LABEL="board-health"
HEALTH_TITLE="Board health"

# Labels kept identical in every repo by `make labels:sync`: name|colour|text.
LABELS="triage|D4C5B0|New, waiting for a first look
phase:1|8FB996|Phase 1: first device for devs
phase:2|B7A6D6|Phase 2: ready for makers
phase:3|E3A77B|Phase 3: ready for everyone
phase:later|C9C2B8|Good idea, not planned into a phase yet"
