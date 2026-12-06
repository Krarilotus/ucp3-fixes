"""Probe the native gatehouse patch on licensed SHC/Extreme executables.

Usage: python tests/check_gatehouse_capture.py --framework <3.0.8/core.lua> <game.exe> [more-game.exe ...]
"""
import argparse
from pathlib import Path

import pefile
from test_modules import aob, unique_hit
from lupa.lua54 import LuaRuntime
from unicorn import Uc, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE
from unicorn.x86_const import UC_X86_REG_EAX, UC_X86_REG_EDI, UC_X86_REG_ESI, UC_X86_REG_ESP


MODULE = Path(__file__).resolve().parents[1] / 'gatehouse-capture-fix'
CAVE = 0x3000000
LORD = 55


def check(path, framework):
    pe = pefile.PE(str(path))
    base, image = pe.OPTIONAL_HEADER.ImageBase, pe.get_memory_mapped_image()
    lua = LuaRuntime(unpack_returned_tuples=True)
    core = lua.execute(framework.read_text(encoding='utf-8'))
    lua.globals().core = core
    lua.globals().utils = lua.table_from({'itob': core.itob})
    lua.globals().package.path = MODULE.as_posix() + '/?.lua'
    changes = {}

    def read(address, count):
        return bytes(changes.get(a, image[a-base] if 0 <= a-base < len(image) else 0)
                     for a in range(address, address + count))

    def scan_unique(pattern):
        rx = aob(pattern)
        return unique_hit([base + match.start() for section in pe.sections
                           if section.Characteristics & 0x20000000
                           for match in rx.finditer(image, section.VirtualAddress,
                               section.VirtualAddress + section.Misc_VirtualSize)])


    def write_code(address, code):
        compiled = core.compile(code, address)
        for offset, byte in enumerate(compiled.values()): changes[address + offset] = byte

    core.AOBScan = scan_unique
    core.readInteger = lambda address: int.from_bytes(read(address, 4), 'little')
    core.readByte = lambda address: read(address, 1)[0]
    core.readBytes = lambda address, count: lua.table_from(read(address, count))
    caves = iter(range(CAVE, CAVE + 0x1000, 0x100))
    core.allocateCode = lambda count: next(caves)
    core.writeCode = write_code

    install = lua.execute('return require("capture").prepare()')
    install()
    site = next(address for address in changes if base <= address < base + len(image))
    # Only the native gatehouse occupancy comparison is patched.
    assert read(site, 1) == b'\xe9'
    original = image[site-base:site-base+10]
    assert original[:3] == b'\x66\x83\xbe' and original[8] == 0x74
    selectable = int.from_bytes(original[3:7], 'little')
    skip = site + 10 + original[9]

    for dying, selectable_flag, expected in ((0, 1, site + 10),
                                             (1, 1, skip), (0, 0, skip)):
        uc = Uc(UC_ARCH_X86, UC_MODE_32)
        code_page = site & ~0xfff
        uc.mem_map(code_page, 0x1000)
        uc.mem_write(code_page, read(code_page, 0x1000))
        uc.mem_map(CAVE, 0x1000)
        uc.mem_write(CAVE, read(CAVE, 0x1000))
        data_page = selectable & ~0xfff
        uc.mem_map(data_page, 0x1000)
        uc.mem_write(selectable - 4, dying.to_bytes(2, 'little'))
        uc.mem_write(selectable, selectable_flag.to_bytes(2, 'little'))
        uc.mem_map(0x3200000, 0x1000)
        uc.reg_write(UC_X86_REG_ESI, 0)
        uc.reg_write(UC_X86_REG_ESP, 0x3200ff0)
        reached = []

        def stop(_, address, size, __):
            if address in (site + 10, skip):
                reached.append(address)
                uc.emu_stop()

        uc.hook_add(UC_HOOK_CODE, stop)
        uc.emu_start(site, skip + 1, count=12)
        assert reached == [expected], (path, dying, selectable_flag, reached)

    # The occupant's troop value (EAX) is added for its owner (EDI); a lord adds 1.
    count = site + 0x23
    assert read(count, 1) == bytes([0xE9]) and image[count-base:count-base+2] == bytes([0x8B, 0x1D])
    unit_type = int.from_bytes(image[site+0xd-base:site+0x11-base], 'little')
    for kind, value, expected in ((LORD, 0, 1), (22, 5, 5), (LORD + 1, 0, 0)):
        uc = Uc(UC_ARCH_X86, UC_MODE_32)
        uc.mem_map(count & ~0xfff, 0x2000)
        uc.mem_write(count & ~0xfff, read(count & ~0xfff, 0x2000))
        uc.mem_map(CAVE, 0x1000)
        uc.mem_write(CAVE, read(CAVE, 0x1000))
        uc.mem_map(unit_type & ~0xfff, 0x1000)
        uc.mem_write(unit_type, kind.to_bytes(2, 'little'))
        building = int.from_bytes(image[count+2-base:count+6-base], 'little')
        if building & ~0xfff != unit_type & ~0xfff:
            uc.mem_map(building & ~0xfff, 0x1000)
        uc.mem_map(0x3200000, 0x1000)
        uc.reg_write(UC_X86_REG_ESI, 0)
        uc.reg_write(UC_X86_REG_EDI, 2)
        uc.reg_write(UC_X86_REG_EAX, value)
        uc.reg_write(UC_X86_REG_ESP, 0x3200f00)
        uc.emu_start(count, count + 10, count=12)
        added = int.from_bytes(uc.mem_read(0x3200f00 + 2 * 4 + 0x38, 4), 'little')
        assert added == expected, (path, kind, value, added)
    return (f'{path.name}: one binding; live occupants count, dying and unselectable occupants do not; '
            'a lord counts 1 for its own player')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--framework', type=Path, required=True)
    parser.add_argument('executables', type=Path, nargs='+')
    args = parser.parse_args()
    for executable in args.executables:
        print(check(executable, args.framework))
