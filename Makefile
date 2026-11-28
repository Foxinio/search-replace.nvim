NVIM ?= nvim
DEPS := nvim-telescope/telescope.nvim nvim-lua/plenary.nvim Foxinio/editable-telescope.nvim
# Directory holding the dependencies; defaults to lazy.nvim's plugin directory.
# EDITABLE_TELESCOPE_PATH overrides editable-telescope alone.
export DEPS_DIR EDITABLE_TELESCOPE_PATH

.PHONY: check test integration smoke usability selection undo fixes deps

check: test integration smoke usability selection undo fixes

test:
	$(NVIM) --headless -u tests/minimal_init.lua -l tests/domain.lua

integration:
	$(NVIM) --headless -u tests/minimal_init.lua "+luafile tests/integration.lua"
	$(NVIM) --headless -u tests/minimal_init.lua -l tests/filters.lua

smoke:
	$(NVIM) --headless -u tests/minimal_init.lua -l tests/smoke.lua

usability:
	$(NVIM) --headless -u tests/minimal_init.lua -l tests/usability.lua

selection:
	$(NVIM) --headless -u tests/minimal_init.lua -l tests/selection.lua

undo:
	$(NVIM) --headless -u tests/minimal_init.lua -l tests/undo.lua

# One file per focused fix.
fixes:
	@for t in tests/fix_*.lua; do [ -e "$$t" ] || continue; \
		$(NVIM) --headless -u tests/minimal_init.lua -l "$$t" || exit 1; done

deps:
	@mkdir -p .deps
	@for r in $(DEPS); do d=".deps/$${r#*/}"; [ -d "$$d" ] || git clone -q --depth 1 "https://github.com/$$r" "$$d"; done
