# Root dispatcher; keep the two clients' dependencies and build systems separate.
WEB_DIR := $(if $(wildcard web/package.json),web,$(if $(and $(wildcard package.json),$(wildcard index.html)),.))
.PHONY: web native

web:
ifeq ($(WEB_DIR),)
	$(error No Web client found: expected web/package.json or the pre-migration root client)
else
	npm --prefix "$(WEB_DIR)" run build
endif

native:
ifeq ($(wildcard ios9-native/Makefile),)
	$(error Native has not migrated yet. Build ios9-native at a11b5bb in a separate checkout; see docs/migration/entrypoints.md)
else
	$(MAKE) -C ios9-native package FINALPACKAGE=1
endif
