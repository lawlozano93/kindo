.PHONY: check run stop install

install:
	uv sync

check:
	uv run python -m scripts.check_setup

run:
	uv run python -m src.main

stop:
	@pkill -f "src.main" && echo "stopped" || echo "nothing running"
