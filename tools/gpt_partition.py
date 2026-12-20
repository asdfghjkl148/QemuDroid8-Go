#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
QemuDroid8-Go — GPT 磁盘镜像小工具（纯 Python 3，无外部依赖）

Android 模拟器的 system.img / vendor.img / userdata.img 有两种形态：
  * GPT 磁盘：前面 1MiB 是保护 MBR + GPT 表，后面跟一个 ext4 分区（system/vendor）
  * 裸 ext4：直接就是文件系统（userdata.img 在 API 27 arm64 包中是这样）

子命令:
  extract  <disk.img> <part.ext4>     从 GPT 磁盘里切出分区内容
  repack   <orig_disk.img> <part.ext4> <out_disk.img> [--align-mb 1]
                                      用新的分区内容重建 GPT 磁盘（保留分区类型 GUID/名字）
  info     <disk.img>                 查看 GPT 分区表
"""
import argparse
import os
import struct
import sys
import zlib

SECTOR = 512
GPT_REV = 0x00010000


def parse_disk(path):
    f = open(path, "rb")
    f.seek(SECTOR)
    hdr = f.read(92)
    sig, rev, hsz, crc, res, cur, bak, first, last, guid, pe_lba, npart, psz, pcrc = struct.unpack(
        "<8sIIIIQQQQ16sQIII", hdr[:92])
    if sig != b"EFI PART":
        raise SystemExit("%s 不是 GPT 磁盘（签名 %r）" % (path, sig))
    f.seek(pe_lba * SECTOR)
    raw_entries = f.read(npart * psz)
    entries = []
    for i in range(npart):
        e = raw_entries[i * psz:(i + 1) * psz]
        if e[:16] == b"\x00" * 16:
            continue
        fl, ll, attrs = struct.unpack("<QQQ", e[32:56])
        name = e[56:128].decode("utf-16le").rstrip("\x00")
        entries.append(dict(index=i, raw=e, first=fl, last=ll, attrs=attrs, name=name,
                            type_guid=e[:16], part_guid=e[16:32]))
    return dict(guid=guid, entries=entries, raw_entries=raw_entries, npart=npart, psz=psz,
                first_usable=first, last_usable=last, f=f)


def build_gpt_disk(orig_disk, part_ext4, out_disk, align_mb=1):
    info = parse_disk(orig_disk)
    if not info["entries"]:
        raise SystemExit("原始磁盘没有分区")
    part = info["entries"][0]
    with open(part_ext4, "rb") as pf:
        sb = pf.read(2048)[1024:]          # 跳过 1KiB 引导块，读 ext4 超级块
        log_bs = struct.unpack("<I", sb[24:28])[0]
        block_size = 1024 << log_bs
        fs_blocks_total = struct.unpack("<I", sb[4:8])[0]
        fs_bytes = fs_blocks_total * block_size
        pf.seek(0)
        data = pf.read(fs_bytes)           # 只取文件系统自身大小，丢掉尾部多余字节
    fs_blocks = len(data) // SECTOR
    if len(data) % SECTOR:
        fs_blocks += 1
    align = max(1, align_mb) * (1024 * 1024 // SECTOR)
    part_sectors = ((fs_blocks + align - 1) // align) * align
    first = 2048
    last = first + part_sectors - 1
    total = last + 34            # 32 个备用分区项 + 1 个备用头 + 最后一块

    # 分区项：保留原类型 GUID / 唯一 GUID / 属性 / 名字，只改起止 LBA
    e = bytearray(part["raw"])
    e[32:48] = struct.pack("<QQ", first, last)   # 分区项偏移 32: first_lba, last_lba
    entries = bytearray(info["raw_entries"])
    entries[part["index"] * info["psz"]:part["index"] * info["psz"] + info["psz"]] = e
    entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    def make_header(cur, bak, first_u, last_u, pe_lba, e_crc):
        h = bytearray(struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", GPT_REV, 92, 0, 0,
                                  cur, bak, first_u, last_u, info["guid"], pe_lba,
                                  info["npart"], info["psz"], e_crc))
        crc = zlib.crc32(bytes(h)) & 0xFFFFFFFF
        h[16:20] = struct.pack("<I", crc)
        return bytes(h)

    mbr = bytearray(512)
    mbr[446:462] = struct.pack("<BBBBBBBBII", 0x00, 0x00, 0x02, 0x00, 0xEE, 0xFF, 0xFF, 0xFF, 1,
                               min(total - 1, 0xFFFFFFFF))
    mbr[510:512] = b"\x55\xAA"

    primary_hdr = make_header(1, total - 1, 34, last, 2, entries_crc)
    backup_hdr = make_header(total - 1, 1, 34, last, total - 33, entries_crc)

    tmp = out_disk + ".tmp"
    with open(tmp, "wb") as f:
        f.write(mbr)                       # LBA0
        f.write(primary_hdr.ljust(SECTOR, b"\x00"))   # LBA1
        f.write(bytes(entries))            # LBA2..33 (128*128=16384 bytes = 32 sectors)
        f.write(b"\x00" * (first * SECTOR - f.tell()))  # 到 LBA 2048
        f.write(data)
        pad = part_sectors * SECTOR - len(data)
        if pad:
            f.write(b"\x00" * pad)
        f.write(bytes(entries))            # 备用分区项
        f.write(backup_hdr.ljust(SECTOR, b"\x00"))
        assert f.tell() == total * SECTOR, (f.tell(), total * SECTOR)
    os.replace(tmp, out_disk)
    print("重建 GPT 磁盘 → %s  分区 [%d..%d] 共 %.1f MiB，总大小 %.1f MiB" %
          (out_disk, first, last, part_sectors * SECTOR / 1048576, total * SECTOR / 1048576))


def cmd_extract(args):
    info = parse_disk(args.disk)
    if not info["entries"]:
        raise SystemExit("没有分区")
    p = info["entries"][0]
    n = (p["last"] - p["first"] + 1) * SECTOR
    with open(args.disk, "rb") as src, open(args.out, "wb") as dst:
        src.seek(p["first"] * SECTOR)
        remain = n
        while remain > 0:
            b = src.read(min(remain, 8 * 1024 * 1024))
            if not b:
                break
            dst.write(b)
            remain -= len(b)
    print("切出分区 '%s' → %s (%.1f MiB)" % (p["name"], args.out, n / 1048576))


def cmd_repack(args):
    build_gpt_disk(args.orig, args.part, args.out, args.align_mb)


def cmd_info(args):
    info = parse_disk(args.disk)
    for e in info["entries"]:
        print("分区 %-12s first=%d last=%d size=%.1f MiB" %
              (e["name"], e["first"], e["last"], (e["last"] - e["first"] + 1) * SECTOR / 1048576))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("extract"); a.add_argument("disk"); a.add_argument("out"); a.set_defaults(func=cmd_extract)
    b = sub.add_parser("repack"); b.add_argument("orig"); b.add_argument("part"); b.add_argument("out")
    b.add_argument("--align-mb", type=int, default=1); b.set_defaults(func=cmd_repack)
    c = sub.add_parser("info"); c.add_argument("disk"); c.set_defaults(func=cmd_info)
    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()