#!/usr/bin/env python3
"""Assemble an ARM source file into a raw GBA ROM image using Xcode's clang.

usage: scripts/asm-rom.py input.s output.gba

Only the .text section is kept. Branch relocations (ARM B/BL, Thumb BL) against
labels in .text are resolved here, since there is no linker step.
"""
import struct, subprocess, sys, tempfile, os

R_ARM_THM_CALL, R_ARM_CALL, R_ARM_JUMP24 = 10, 28, 29

def link_text(obj):
    data = open(obj, 'rb').read()
    assert data[:4] == b'\x7fELF' and data[4] == 1, 'expected ELF32'
    shoff, = struct.unpack_from('<I', data, 0x20)
    shentsize, shnum, shstrndx = struct.unpack_from('<HHH', data, 0x2E)
    sections = [struct.unpack_from('<IIIIIIIIII', data, shoff + i * shentsize) for i in range(shnum)]
    def cstr(table, off):
        start = sections[table][4] + off
        return data[start:data.index(b'\0', start)].decode()
    names = [cstr(shstrndx, s[0]) for s in sections]
    text_index = names.index('.text')
    t = sections[text_index]
    text = bytearray(data[t[4]:t[4] + t[5]])

    if '.rel.text' in names:
        rel = sections[names.index('.rel.text')]
        symtab = sections[rel[6]]
        for off in range(rel[4], rel[4] + rel[5], 8):
            where, info = struct.unpack_from('<II', data, off)
            sym, kind = info >> 8, info & 0xFF
            _, value, _, _, shndx = struct.unpack_from('<IIIBxH', data, symtab[4] + sym * 16)
            if shndx != text_index:
                sys.exit(f'error: relocation against a symbol outside .text at {where:#x}')
            if kind in (R_ARM_CALL, R_ARM_JUMP24):
                ins, = struct.unpack_from('<I', text, where)
                addend = ((ins & 0xFFFFFF) ^ 0x800000) - 0x800000
                offset = (value - where + (addend << 2)) >> 2
                struct.pack_into('<I', text, where, (ins & 0xFF000000) | (offset & 0xFFFFFF))
            elif kind == R_ARM_THM_CALL:
                offset = (value & ~1) - (where + 4)
                hi = 0xF000 | ((offset >> 12) & 0x7FF)
                lo = 0xF800 | ((offset >> 1) & 0x7FF)
                struct.pack_into('<HH', text, where, hi, lo)
            else:
                sys.exit(f'error: unsupported relocation type {kind} at {where:#x}')
    return bytes(text)

def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, out = sys.argv[1:]
    with tempfile.TemporaryDirectory() as tmp:
        obj = os.path.join(tmp, 'rom.o')
        subprocess.run(['xcrun', 'clang', '--target=armv4t-none-eabi', '-c', '-x', 'assembler', src, '-o', obj], check=True)
        rom = link_text(obj)
    open(out, 'wb').write(rom)
    print(f'{out}: {len(rom)} bytes')

main()
