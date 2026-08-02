.PHONY: check run stop install package launchd-install launchd-uninstall launchd-status

install:
	uv sync

check:
	uv run python -m scripts.check_setup

run:
	uv run python -m src.main

stop:
	@pkill -f "src.main" && echo "stopped" || echo "nothing running"

package:
	@./scripts/package.sh $(V)

launchd-install:
	@./scripts/launchd.sh install

launchd-uninstall:
	@./scripts/launchd.sh uninstall

launchd-status:
	@./scripts/launchd.sh status
