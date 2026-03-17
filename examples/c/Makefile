# Build the C example against zig-jsonschema
# Run `zig build -Doptimize=ReleaseFast` from the repo root first.

REPO_ROOT := ../..
CFLAGS    := -I$(REPO_ROOT)/zig-out/include
LDFLAGS   := -L$(REPO_ROOT)/zig-out/lib -ljsonschema -lc -lm

validate: validate.c
	$(CC) -o $@ $< $(CFLAGS) $(LDFLAGS)

clean:
	rm -f validate

.PHONY: clean
