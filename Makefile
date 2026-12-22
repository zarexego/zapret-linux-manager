SHELL := /bin/bash
SHELLCHECK ?= shellcheck
BASH_FILES := zapretctl tune.sh install.sh uninstall.sh $(wildcard engine/*.sh engine/services.d/*.sh scripts/*.sh tests/*.sh)

.PHONY: check bash-syntax shellcheck test package clean

check: bash-syntax shellcheck

bash-syntax:
	@for f in $(BASH_FILES); do bash -n "$$f" || exit 1; done
	@echo "bash -n: OK"

shellcheck:
	@if ! command -v "$(SHELLCHECK)" >/dev/null 2>&1; then \
		echo "shellcheck не найден (задайте SHELLCHECK=/путь/к/shellcheck)" >&2; exit 1; \
	fi
	@$(SHELLCHECK) -S warning $(BASH_FILES)
	@echo "shellcheck: OK"

test: bash-syntax
	@bash tests/run.sh

package:
	@bash scripts/package.sh

clean:
	rm -rf dist
