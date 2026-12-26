.PHONY: check

# What CI runs.
check:
	stylua --check lua tests
	shellcheck install.sh lua/beads/helper.sh tests/*.sh docs/assets/tapes/tour.sh docs/assets/tapes/record.sh
	sh tests/helper_test.sh
	sh tests/install_test.sh
	SHELL_UNDER_TEST=dash sh tests/install_test.sh
	@for t in tests/*_test.lua; do luajit $$t || exit 1; done
