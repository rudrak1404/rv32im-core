"""System memory behind the AXI slave: the same map as tb/tb_top.sv.

  0x8000_0000 ..  RAM, 4 MB, loaded from the program image
  0x1000_0000     console: a byte store prints a character
  0x1000_0010     scratch register (read/write, uncached)
Any other address answers DECERR.
"""
BASE = 0x8000_0000
RAM_BYTES = 4 * 1024 * 1024
CONSOLE = 0x1000_0000
SCRATCH = 0x1000_0010


class Memory:
    def __init__(self):
        self.ram = bytearray(RAM_BYTES)
        self.scratch = 0
        self.console = []

    def load(self, image_path):
        """Clear RAM and copy the program image (objcopy -O binary) to BASE."""
        data = open(image_path, "rb").read()
        if len(data) > RAM_BYTES:
            raise ValueError(f"{image_path}: {len(data)} bytes do not fit in RAM")
        self.ram[:] = bytes(RAM_BYTES)
        self.ram[:len(data)] = data
        self.scratch = 0
        self.console = []

    @staticmethod
    def in_ram(addr):
        return BASE <= addr < BASE + RAM_BYTES

    def mapped_read(self, addr):
        return self.in_ram(addr) or addr == SCRATCH

    def mapped_write(self, addr):
        return self.in_ram(addr) or addr in (SCRATCH, CONSOLE)

    def read(self, addr):
        """Word read (AXI addresses are word aligned)."""
        if self.in_ram(addr):
            off = (addr - BASE) & ~3
            return int.from_bytes(self.ram[off:off + 4], "little")
        if addr == SCRATCH:
            return self.scratch
        return 0

    def write(self, addr, data, strb):
        if self.in_ram(addr):
            off = (addr - BASE) & ~3
            for b in range(4):
                if strb >> b & 1:
                    self.ram[off + b] = (data >> (8 * b)) & 0xFF
        elif addr == SCRATCH:
            for b in range(4):
                if strb >> b & 1:
                    mask = 0xFF << (8 * b)
                    self.scratch = (self.scratch & ~mask) | (data & mask)
        elif addr == CONSOLE and strb & 1:
            self.console.append(chr(data & 0xFF))
