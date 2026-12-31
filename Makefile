# Board tooling for the whole org. Arguments pass through as environment
# variables, so titles with spaces work: make board:add title="Fix the thing".
export repo title body body_file phase area parent status ref REPORT

BOARD := scripts/board.sh

.PHONY: help board\:add board\:set board\:sync board\:audit labels\:sync lint\:check workflows\:check

## help: Show available commands
help:
	@echo "Available commands:"
	@echo ""
	@sed -n 's/^## //p' $(MAKEFILE_LIST) | awk '{ i = index($$0, ": "); if (i) printf "  %-14s %s\n", substr($$0, 1, i - 1), substr($$0, i + 2); else print "" }'

## board:add: New issue, on the board in one step — make board:add repo=docs title="..." phase=2 area=Design [parent=docs#6] [body="..." | body_file=notes.md] [status=Todo]
board\:add:
	@$(BOARD) add

## board:set: Change an issue's board fields — make board:set ref=device#25 [status=...] [phase=...] [area=...] [parent=app#20]
board\:set:
	@$(BOARD) set

## board:sync: Make every issue's phase:N label match the board's Phase field
board\:sync:
	@$(BOARD) sync

## board:audit: List issues off the board, missing fields or out of step (REPORT=1 updates the pinned issue)
board\:audit:
	@$(BOARD) audit

## labels:sync: Create or update the shared labels (triage, phase:*) in every repo
labels\:sync:
	@$(BOARD) labels

## lint:check: Check the scripts with shellcheck and bash -n
lint\:check:
	@bash -n $(BOARD) scripts/board.config.sh
	@if command -v shellcheck >/dev/null; then shellcheck --external-sources $(BOARD); else echo "shellcheck not installed, skipped"; fi

## workflows:check: Check that workflows build their JSON with jq, and test that check
workflows\:check:
	@bash scripts/test-check-workflow-json.sh
	@bash scripts/check-workflow-json.sh
