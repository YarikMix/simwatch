INSTALL_DIR ?= /Applications

.PHONY: install
install:
	/bin/bash Scripts/install.sh "$(INSTALL_DIR)"
