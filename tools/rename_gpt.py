import struct, sys, zlib
def rename(src, dst, newname):
    data = bytearray(open(src,'rb').read())
    SECTOR=512
    sig, rev, hsz, crc, res, cur, bak, first, last, guid, pe_lba, npart, psz, pcrc = struct.unpack('<8sIIIIQQQQ16sQIII', bytes(data[SECTOR:SECTOR+92]))
    assert sig == b'EFI PART'
    for hdr_lba, pe in ((1, pe_lba), (last+1 if last else None, None)):
        pass
    # primary
    def fix(hdr_lba, pe_lba):
        h = bytearray(data[hdr_lba*SECTOR : hdr_lba*SECTOR+hsz])
        raw = bytearray(data[pe_lba*SECTOR : pe_lba*SECTOR + npart*psz])
        for i in range(npart):
            e = raw[i*psz:(i+1)*psz]
            if e[:16] == b'\x00'*16: continue
            nm = newname.encode('utf-16le')
            raw[i*psz+56:(i+1)*psz-0] = nm + b'\x00'*(72-len(nm))
        data[pe_lba*SECTOR: pe_lba*SECTOR+npart*psz] = raw
        pcrc_new = zlib.crc32(bytes(raw)) & 0xffffffff
        struct.pack_into('<I', h, 88, pcrc_new)
        struct.pack_into('<I', h, 16, 0)
        hcrc = zlib.crc32(bytes(h[:hsz])) & 0xffffffff
        struct.pack_into('<I', h, 16, hcrc)
        data[hdr_lba*SECTOR: hdr_lba*SECTOR+hsz] = h
    fix(1, pe_lba)
    # backup header
    b = bytes(data[SECTOR+32:SECTOR+40])
    bak_lba = struct.unpack('<Q', b)[0]
    bh = struct.unpack('<Q', bytes(data[bak_lba*SECTOR+72:bak_lba*SECTOR+80]))[0]
    fix(bak_lba, bh)
    open(dst,'wb').write(data)
if __name__ == '__main__':
    # 用法: rename_gpt.py <src.img> <new_partname> [dst.img]
    # 不传 dst 时原地改写
    src = sys.argv[1]
    newname = sys.argv[2]
    dst = sys.argv[3] if len(sys.argv) > 3 else src
    rename(src, dst, newname)
    print('renamed', src, '->', dst, 'partition name =', newname)
