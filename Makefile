# Two independent client build entrypoints; install each client's dependencies first.
.PHONY: web native

web:
ifeq ($(wildcard web/package.json),)
	$(error No Web client found: expected web/package.json)
else
	npm --prefix web run build
endif

native:
ifeq ($(wildcard ios9-native/Makefile),)
	$(error No native client found: expected ios9-native/Makefile)
else
	$(MAKE) -C ios9-native package FINALPACKAGE=1
endif
