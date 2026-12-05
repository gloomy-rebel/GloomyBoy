#!/usr/bin/env python3
"""Assemble an ARM source file into a raw GBA ROM image using Xcode's clang.

usage: scripts/asm-rom.py input.s output.gba

Only the .text section is extracted, so the source must be position-independent
within one section (local branches and literal pools are fine).
"""
import struct, subprocess, sys, tempfile, os

def text_section(obj):
    data = open(obj, 'rb').read()
    assert data[:4] == b'\x7fELF' and data[4] == 1, 'expected ELF32'
    shoff, = struct.unpack_from('<I', data, 0x20)
    shentsize, shnum, shstrndx = struct.unpack_from('<HHH', data, 0x2E)
    sections = [struct.unpack_from('<IIIIIIIIII', data, shoff + i * shentsize) for i in range(shnum)]
    strtab = sections[shstrndx]
    def name(off):
        start = strtab[4] + off
        return data[start:data.index(b'\0', start)].decode()
    for s in sections:
        if name(s[0]) == '.rel.text':
            sys.exit('error: unresolved relocations in .text')
    for s in sections:
        if name(s[0]) == '.text':
            return data[s[4]:s[4] + s[5]]
    sys.exit('error: no .text section')

def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, out = sys.argv[1:]
    with tempfile.TemporaryDirectory() as tmp:
        obj = os.path.join(tmp, 'rom.o')
        subprocess.run(['xcrun', 'clang', '--target=armv4t-none-eabi', '-c', '-x', 'assembler', src, '-o', obj], check=True)
        rom = text_section(obj)
    open(out, 'wb').write(rom)
    print(f'{out}: {len(rom)} bytes')

main()
