# Built by setup/enable-thunar-plugin.sh; `make` alone leaves the .so here.
CFLAGS ?= -O2 -Wall -Wextra
PKG    := thunarx-3

thunar-stoa.so: thunar-stoa.c
	$(CC) -std=gnu11 $(CFLAGS) -fPIC -shared -o $@ $< $$(pkg-config --cflags --libs $(PKG)) $(LDFLAGS)

clean:
	rm -f thunar-stoa.so

.PHONY: clean
