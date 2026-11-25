# -*- coding: utf-8 -*-
"""从 Windows PE 文件中提取嵌入的图标资源，保存为 PNG 便于辨认。"""
import io
import struct
import sys
from PIL import Image


def u16(data, off):
    return struct.unpack_from('<H', data, off)[0]


def u32(data, off):
    return struct.unpack_from('<I', data, off)[0]


def rva_to_off(data, sections, rva):
    for va, vsize, raw, rawsize in sections:
        if va <= rva < va + rawsize:
            off = raw + (rva - va)
            if 0 <= off < len(data):
                return off
    return None


def parse_dir(data, base):
    if base + 16 > len(data):
        return []
    nnamed, nid = u16(data, base + 12), u16(data, base + 14)
    out = []
    for i in range(nnamed + nid):
        ent = base + 16 + i * 8
        if ent + 8 > len(data):
            break
        out.append((u32(data, ent), u32(data, ent + 4)))
    return out


def extract_icons(exe_path):
    data = open(exe_path, 'rb').read()
    pe = u32(data, 0x3C)
    assert data[pe:pe + 4] == b'PE\0\0', 'not PE'
    coff = pe + 4
    nsec = u16(data, coff + 2)
    optsize = u16(data, coff + 16)
    opt = coff + 20
    magic = u16(data, opt)
    dd = opt + (112 if magic == 0x20B else 96)
    res_rva = u32(data, dd + 8)
    sec_off = opt + optsize
    sections = []
    for i in range(nsec):
        s = sec_off + i * 40
        vsize, va, rawsize, raw = u32(data, s + 8), u32(data, s + 12), u32(data, s + 16), u32(data, s + 20)
        sections.append((va, vsize, raw, rawsize))
    res_base = rva_to_off(data, sections, res_rva)
    if res_base is None:
        return []
    groups, raw_icons = {}, {}
    for typ_val, typ_off in parse_dir(data, res_base):
        typ = typ_val & 0xFFFFFFFF
        if typ not in (3, 14):
            continue
        d2_base = res_base + (typ_off & 0x7FFFFFFF)
        for name_val, name_off in parse_dir(data, d2_base):
            if name_off & 0x80000000:
                lang_base = res_base + (name_off & 0x7FFFFFFF)
                langs = parse_dir(data, lang_base)
            else:
                langs = [(name_val, name_off)]
            for _lang_val, lang_off in langs:
                if lang_off & 0x80000000:
                    continue
                de = res_base + lang_off
                if de + 8 > len(data):
                    continue
                rva, size = u32(data, de), u32(data, de + 4)
                off = rva_to_off(data, sections, rva)
                if off is None or off + size > len(data):
                    continue
                if typ == 14:
                    groups[name_val & 0xFFFF] = data[off:off + size]
                else:
                    raw_icons[name_val & 0xFFFF] = data[off:off + size]
    images = []
    for gid, grp in groups.items():
        if len(grp) < 6:
            continue
        cnt = u16(grp, 4)
        entries = []
        for i in range(cnt):
            e = 6 + i * 14
            if e + 14 > len(grp):
                break
            w, h, cc, rsv, planes, bpp, bytes_res, nid = struct.unpack_from('<BBBBHHII', grp, e)
            blob = raw_icons.get(nid & 0xFFFF)
            if blob:
                entries.append((w or 256, h or 256, blob))
        header = struct.pack('<HHH', 0, 1, len(entries))
        offset = 6 + 16 * len(entries)
        dirs, blobs = b'', b''
        for w, h, blob in entries:
            dirs += struct.pack('<BBBBHHII', w % 256, h % 256, 0, 0, 1, 32, len(blob), offset)
            blobs += blob
            offset += len(blob)
        try:
            im = Image.open(io.BytesIO(header + dirs + blobs))
            im.load()
            images.append((gid, im.convert('RGBA')))
        except Exception as ex:
            print('  decode group', gid, 'failed', ex, file=sys.stderr)
    return images


if __name__ == '__main__':
    for exe in sys.argv[1:]:
        print('EXE', exe)
        try:
            imgs = extract_icons(exe)
            for idx, (gid, im) in enumerate(imgs):
                out = exe.rsplit('.', 1)[0] + '_icon_%s_%d.png' % (gid, idx)
                im.save(out)
                print('  saved', out, im.size)
        except Exception as ex:
            import traceback
            traceback.print_exc()
            print('  FAILED', repr(ex), file=sys.stderr)
