#!/usr/bin/env python3
"""Convert a flat binary (objcopy -O binary, based at 0x80000000) into a
$readmemh image: one little-endian 32-bit word per line."""
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: elf2hex.py <in.bin> <out.hex>", file=sys.stderr)
        return 2
    data = open(sys.argv[1], "rb").read()
    data += b"\0" * (-len(data) % 4)
    with open(sys.argv[2], "w", newline="\n") as f:
        for i in range(0, len(data), 4):
            f.write("%08x\n" % int.from_bytes(data[i:i + 4], "little"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
