# jacket-tsomem: integer-register memcpy/memset for programs in hardware TSO mode (arm64 only).
CFLAGS = -O2 -fPIC -mgeneral-regs-only -fno-builtin -fno-tree-loop-distribute-patterns -Wall
libjacket-tsomem.so: tsomem.c
	$(CC) $(CFLAGS) -shared -o $@ $<
