"""Verify the USB configuration in the device trees appended to an RMX1971 kernel."""

import hashlib
import json
import pathlib
import struct
import sys
import time
import zlib


def verify_tree(tree, offset, strings, structure_size, index):
    nodes = []
    relevant = {}
    end = offset + structure_size
    while offset < end:
        token, = struct.unpack_from(">I", tree, offset)
        offset += 4
        if token == 1:  # FDT_BEGIN_NODE
            terminator = tree.index(0, offset)
            nodes.append(tree[offset:terminator])
            offset = (terminator + 4) & ~3
        elif token == 2:  # FDT_END_NODE
            nodes.pop()
        elif token == 3:  # FDT_PROP
            size, name_offset = struct.unpack_from(">II", tree, offset)
            offset += 8
            value = tree[offset:offset + size]
            offset = (offset + size + 3) & ~3
            start = strings + name_offset
            name = tree[start:tree.index(0, start)]
            if (nodes[-1], name) in {
                (b"dwc3@a600000", b"maximum-speed"),
                (b"dwc3@a600000", b"usb-phy"),
                (b"ssphy@88e8000", b"status"),
                (b"usb_nop_phy", b"phandle"),
            }:
                relevant[nodes[-1], name] = value
        elif token == 9:  # FDT_END
            break
        elif token != 4:  # FDT_NOP
            raise ValueError(f"Invalid device tree token {token}")
    speed = relevant.get((b"dwc3@a600000", b"maximum-speed"))
    status = relevant.get((b"ssphy@88e8000", b"status"))
    phy = relevant.get((b"dwc3@a600000", b"usb-phy"), b"")
    nop = relevant.get((b"usb_nop_phy", b"phandle"))
    if speed != b"high-speed\0" or status != b"disabled\0" or not nop or phy[4:] != nop:
        raise ValueError(f"Device tree {index} lacks the OEM USB2 settings: speed={speed!r}, "
                         f"SuperSpeed PHY={status!r}, USB PHY handles={phy.hex()}, dummy PHY={nop!r}")


def verify_boot(boot):
    if len(boot) != 64 * 1024 * 1024 or not boot.startswith(b"ANDROID!") or boot[-64:-60] != b"AVBf":
        raise ValueError("Unexpected RMX1971 boot image")
    kernel_size, = struct.unpack_from("<I", boot, 8)
    page, version = struct.unpack_from("<II", boot, 36)
    if (page, version) != (4096, 1):
        raise ValueError("Unexpected RMX1971 boot header")
    kernel = zlib.decompressobj(31)
    kernel.decompress(boot[page:page + kernel_size])
    if not kernel.eof:
        raise ValueError("Incomplete compressed kernel")

    dtbs = kernel.unused_data
    position = 0
    trees = 0
    while (start := dtbs.find(b"\xd0\x0d\xfe\xed", position)) >= 0:
        _, size, structure, strings, _, _, _, _, _, structure_size = struct.unpack_from(">10I", dtbs, start)
        if size > len(dtbs) - start or structure + structure_size > size or strings >= size:
            raise ValueError("Invalid appended device tree size")
        verify_tree(dtbs[start:start + size], structure, strings, structure_size, trees)
        trees += 1
        position = start + size
    if not trees:
        raise ValueError("No device trees found in the compiled kernel")
    return trees


if __name__ == "__main__":
    image = pathlib.Path(sys.argv[1])
    boot = image.read_bytes()
    trees = verify_boot(boot)
    print(json.dumps(dict(filename=image.name, size=len(boot), sha256=hashlib.sha256(boot).hexdigest(),
                          datetime=int(time.time()), source_sha256=sys.argv[2], usb2_trees=trees),
                     separators=(",", ":")))
