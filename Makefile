.PHONY: check

# What CI runs.
check:
	stylua --check lua tests
	shellcheck install.sh lua/beads/helper.sh tests/*.sh docs/assets/tapes/tour.sh
	sh tests/helper_test.sh
	sh tests/install_test.sh
	SHELL_UNDER_TEST=dash sh tests/install_test.sh
	diff -r tests/golden design/frames
	@for t in tests/*_test.lua; do luajit $$t || exit 1; done
