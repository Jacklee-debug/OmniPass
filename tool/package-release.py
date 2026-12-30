#!/usr/bin/env python3
"""Publish verified OmniPass internal-test artifacts to the local release directory."""

import argparse
from collections import deque
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
from struct import Struct
import subprocess
import tempfile
import unicodedata
import zipfile
import zlib

from artifact_guard import check_artifact

PACKAGE_ID = "com.omnipass.omnipass"
# Public certificate fingerprint from the established Android release key.
# Do not derive the expected signer from the artifacts being delivered.
ANDROID_RELEASE_CERT = "004d525682253fa50abcb3906b39ac6b2e026f8789a7888655bc967a0ea626c6"
ZIP_END = Struct("<4s4H2IH")
ZIP_LOCAL = Struct("<4s5H3I2H")
ZIP_DESCRIPTOR = Struct("<3I")
ZIP_EXTRA = Struct("<HH")


def _sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _checksum_manifest(sums):
    return "".join(f"{digest}  {name}\n" for name, digest in sums.items())


def _check_zip_extra(extra):
    while extra:
        if len(extra) < ZIP_EXTRA.size:
            raise ValueError("macOS ZIP 附加字段不完整")
        field, size = ZIP_EXTRA.unpack_from(extra)
        end = ZIP_EXTRA.size + size
        # These fields carry timestamps or UID/GID. Path overrides and
        # alternate size/address representations can change extractor behavior.
        if end > len(extra) or field not in (0x5855, 0x5455, 0x7875):
            raise ValueError("macOS ZIP 包含不支持的附加字段")
        extra = extra[end:]


def _check_zip_payload(stream, entry):
    # Verify the declared compressed span as well as the extracted data. A
    # deflate stream can end early even when its advertised span fills a gap.
    invalid = ValueError("macOS ZIP 数据长度或校验值不一致")
    inflater = (
        zlib.decompressobj(-zlib.MAX_WBITS)
        if entry.compress_type == zipfile.ZIP_DEFLATED else None
    )
    remaining = entry.compress_size
    unpacked = 0
    crc = 0
    while remaining:
        data = stream.read(min(remaining, 1024 * 1024))
        if not data:
            raise invalid
        remaining -= len(data)
        while data:
            if inflater is None:
                decoded, data = data, b""
            else:
                try:
                    decoded = inflater.decompress(data, 1024 * 1024)
                except zlib.error as error:
                    raise invalid from error
                if inflater.unused_data or (inflater.eof and remaining):
                    raise invalid
                data = inflater.unconsumed_tail
            unpacked += len(decoded)
            if unpacked > entry.file_size:
                raise invalid
            crc = zlib.crc32(decoded, crc)
    if (inflater is not None and not inflater.eof) or (unpacked, crc) != (entry.file_size, entry.CRC):
        raise invalid


def _check_zip_layout(stream, archive):
    """Each byte before the directory belongs to exactly one listed local record."""
    invalid = ValueError("macOS ZIP 本地记录与中央目录不一致")
    entries = sorted(archive.infolist(), key=lambda entry: entry.header_offset)
    size = stream.seek(0, os.SEEK_END)
    tail_start = max(0, size - ZIP_END.size - 65535)
    stream.seek(tail_start)
    tail = stream.read()
    end = tail.rfind(b"PK\x05\x06")
    if not entries or end < 0 or end + ZIP_END.size > len(tail):
        raise invalid
    _, disk, directory_disk, disk_count, count, cd_size, cd_start, comment = (
        ZIP_END.unpack_from(tail, end)
    )
    if (
        disk or directory_disk or disk_count != count or count != len(entries)
        or cd_start != archive.start_dir
        or cd_start + cd_size != tail_start + end
        or end + ZIP_END.size + comment != len(tail)
        or entries[0].header_offset != 0
    ):
        raise invalid

    for index, entry in enumerate(entries):
        _check_zip_extra(entry.extra)
        next_offset = entries[index + 1].header_offset if index + 1 < len(entries) else cd_start
        stream.seek(entry.header_offset)
        raw = stream.read(ZIP_LOCAL.size)
        if len(raw) != ZIP_LOCAL.size:
            raise invalid
        magic, _, flags, method, _, _, crc, packed, unpacked, name_len, extra_len = ZIP_LOCAL.unpack(raw)
        if (
            magic != b"PK\x03\x04"
            or flags != entry.flag_bits
            or flags & ~0x080E
            or method != entry.compress_type
            or method not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
            or entry.volume != 0
        ):
            raise invalid
        encoding = "utf-8" if flags & 0x0800 else "cp437"
        if stream.read(name_len) != entry.orig_filename.encode(encoding):
            raise invalid
        extra = stream.read(extra_len)
        if len(extra) != extra_len:
            raise invalid
        _check_zip_extra(extra)
        data_end = stream.tell() + entry.compress_size
        gap = next_offset - data_end
        expected = (entry.CRC, entry.compress_size, entry.file_size)
        local = (crc, packed, unpacked)
        if not flags & 0x0008:
            if gap != 0 or local != expected:
                raise invalid
            _check_zip_payload(stream, entry)
            continue
        if gap not in (ZIP_DESCRIPTOR.size, ZIP_DESCRIPTOR.size + 4):
            raise invalid
        if any(value not in (0, declared) for value, declared in zip(local, expected)):
            raise invalid
        _check_zip_payload(stream, entry)
        if gap == ZIP_DESCRIPTOR.size + 4 and stream.read(4) != b"PK\x07\x08":
            raise invalid
        raw = stream.read(ZIP_DESCRIPTOR.size)
        if len(raw) != ZIP_DESCRIPTOR.size or ZIP_DESCRIPTOR.unpack(raw) != expected:
            raise invalid


def _fold_path_part(part):
    return unicodedata.normalize("NFC", part).casefold()


def _check_macos_archive_paths(archive_path):

    paths = {}
    links = {}
    with archive_path.open("rb") as stream, zipfile.ZipFile(stream) as archive:
        _check_zip_layout(stream, archive)
        for entry in archive.infolist():
            name = entry.filename.removesuffix("/")
            parts = name.split("/")
            if (entry.orig_filename != entry.filename or parts[0] != "omnipass.app"
                or any(part in ("", ".", "..", "._", "._.", "._..") or "\\" in part
                       for part in parts)):
                raise ValueError("macOS 包包含无效路径")
            path = tuple(map(_fold_path_part, parts))
            if path in paths:
                raise ValueError("macOS 包包含重复路径")
            mode = stat.S_IFMT(entry.external_attr >> 16)
            if (
                mode not in (0, stat.S_IFREG, stat.S_IFDIR, stat.S_IFLNK)
                or (mode != 0 and (mode == stat.S_IFDIR) != entry.is_dir())
            ):
                raise ValueError("macOS 包包含无效文件类型")
            paths[path] = mode or (stat.S_IFDIR if entry.is_dir() else stat.S_IFREG)
            with archive.open(entry) as content:
                if mode != stat.S_IFLNK:
                    continue
                if entry.file_size > 4096:
                    raise ValueError("macOS 包包含无效符号链接")
                target = content.read().decode("utf-8")
            if not target or target.startswith("/") or "\0" in target:
                raise ValueError("macOS 包包含无效符号链接")
            links[path] = target.split("/")

    for path in paths:
        if any(path[:length] in links for length in range(1, len(path))):
            raise ValueError("macOS 包包含经符号链接写入的路径")
    for path, target in links.items():
        if len(path) == 1:
            raise ValueError("macOS 包的应用目录不能是符号链接")
        resolved = list(path[:-1])
        remaining = deque(target)
        followed = 0
        while remaining:
            part = remaining.popleft()
            if part in ("", "."):
                continue
            if part == "..":
                if len(resolved) == 1:
                    raise ValueError("macOS 包包含越界的符号链接")
                resolved.pop()
                continue
            resolved.append(_fold_path_part(part))
            alias = links.get(tuple(resolved))
            if alias is not None:
                followed += 1
                if followed > 40:
                    raise ValueError("macOS 包包含循环或过深的符号链接")
                resolved.pop()
                remaining.extendleft(reversed(alias))

    expected = {path: mode for path, mode in paths.items() if not path[-1].startswith("._")}
    for path in paths:
        for length in range(1, len(path)):
            if expected.setdefault(path[:length], stat.S_IFDIR) != stat.S_IFDIR:
                raise ValueError("macOS 包目录与文件发生冲突")
    for path in paths:
        if path[-1].startswith("._") and (
            paths[path] != stat.S_IFREG or (*path[:-1], path[-1][2:]) not in expected
        ):
            raise ValueError("macOS 包包含无对应文件的 AppleDouble 元数据")
    return expected, links


def _verify_extracted_macos_tree(directory, expected, links):
    found = {}
    for root, directories, filenames in os.walk(directory, followlinks=False):
        for name in (*directories, *filenames):
            path = Path(root) / name
            key = tuple(map(_fold_path_part, path.relative_to(directory).parts))
            mode = stat.S_IFMT(path.lstat().st_mode)
            if key in found or expected.get(key) != mode:
                raise ValueError("macOS 解包结果与 ZIP 目录不一致")
            if mode == stat.S_IFLNK and os.readlink(path) != "/".join(links[key]):
                raise ValueError("macOS 解包后的符号链接与 ZIP 目录不一致")
            found[key] = mode
    if found != expected:
        raise ValueError("macOS 解包结果与 ZIP 目录不一致")


def _verify_macos(archive_path, version, build, codesign):
    expected, links = _check_macos_archive_paths(archive_path)
    with tempfile.TemporaryDirectory(dir=archive_path.parent.parent) as tmp:
        # ditto restores the archive's AppleDouble metadata as extended
        # attributes. An ordinary ZIP extraction leaves them as added files,
        # changing the signed resource tree.
        extraction = subprocess.run(
            ["/usr/bin/ditto", "-x", "-k", str(archive_path), tmp],
            check=True, capture_output=True,
        )
        if extraction.stderr.strip():
            raise ValueError("macOS ZIP 解包报告异常")
        directory = Path(tmp)
        _verify_extracted_macos_tree(directory, expected, links)
        bundle = directory / "omnipass.app"

        plist = bundle / "Contents" / "Info.plist"
        runner = bundle / "Contents" / "MacOS" / "omnipass"
        if any(path.is_symlink() or not path.is_file() for path in (plist, runner)):
            raise ValueError("macOS 包缺少应用清单或可执行文件")
        if not os.access(runner, os.X_OK):
            raise ValueError("macOS 包的主程序不可执行")
        with plist.open("rb") as stream:
            info = plistlib.load(stream)
        if (not isinstance(info, dict)
            or info.get("CFBundleIdentifier") != PACKAGE_ID
            or info.get("CFBundleExecutable") != runner.name
            or info.get("CFBundleShortVersionString") != version
            or str(info.get("CFBundleVersion")) != str(build)):
            raise ValueError("macOS 包的应用标识或版本不匹配")
        try:
            subprocess.run(
                [codesign, "--verify", "--deep", "--strict",
                 f'-R=identifier "{PACKAGE_ID}"', str(bundle)],
                check=True, capture_output=True,
            )
        except subprocess.CalledProcessError as error:
            raise ValueError("macOS 应用签名或完整性校验失败") from error


def _verify_artifacts(directory, prefix, version, build, aapt, codesign):
    apksigner = str(Path(shutil.which(aapt) or aapt).with_name("apksigner"))
    for abi, offset in (("armeabi-v7a", 1000), ("arm64-v8a", 2000)):
        path = directory / f"omnipass-{prefix}-{abi}.apk"
        badging = subprocess.run(
            [aapt, "dump", "badging", str(path)], check=True, capture_output=True,
            text=True,
        ).stdout.splitlines()
        package = (
            f"package: name='{PACKAGE_ID}' versionCode='{offset + build}' "
            f"versionName='{version}'"
        )
        if not any(line.startswith(package + " ") or line == package for line in badging):
            raise ValueError(f"{path.name} 的包名或版本不匹配")
        if f"native-code: '{abi}'" not in badging:
            raise ValueError(f"{path.name} 的架构不匹配")
        try:
            output = subprocess.check_output(
                [apksigner, "verify", "--verbose", "--print-certs", str(path)],
                stderr=subprocess.PIPE, text=True,
            ).splitlines()
        except subprocess.CalledProcessError as error:
            raise ValueError(f"{path.name} 的签名校验失败") from error
        # apksigner 输出格式随 build-tools 版本变化：
        #   ≤36.x: "Signer #1 certificate SHA-256 digest: <hex>"
        #   37.x : "V3.0 Signer: certificate SHA-256 digest: <hex>"
        # 两种都要认，否则同一把证书会被判成「与发布证书不符」。
        cert_patterns = (
            re.compile(r"^Signer #\d+ certificate SHA-256 digest: (\w+)$"),
            re.compile(r"^V\d+\.\d+ Signer: certificate SHA-256 digest: (\w+)$"),
        )
        certs = []
        for line in output:
            for pattern in cert_patterns:
                match = pattern.fullmatch(line)
                if match:
                    certs.append(match[1].lower())
                    break
        if certs != [ANDROID_RELEASE_CERT]:
            raise ValueError(f"{path.name} 的签名证书与发布证书不符")
        if any(
            f"Verified using v{scheme} scheme (APK Signature Scheme v{scheme}): true" not in output
            for scheme in (2, 3)
        ):
            raise ValueError(f"{path.name} 缺少有效的 v2 或 v3 签名")

    _verify_macos(directory / f"OmniPass-{prefix}-macos.zip", version, build, codesign)


def publish(staging, releases, version, build, aapt, *, codesign="/usr/bin/codesign"):
    prefix = f"{version}-build{build}"
    binaries = (
        f"omnipass-{prefix}-armeabi-v7a.apk",
        f"omnipass-{prefix}-arm64-v8a.apk",
        f"OmniPass-{prefix}-macos.zip",
    )
    entries = (*binaries, "BUILD-INFO.txt", "内测说明.md")
    releases.mkdir(parents=True, exist_ok=True)
    destination = releases / f"v{prefix}"

    with tempfile.TemporaryDirectory(prefix=".staging-", dir=releases) as tmp:
        candidate = Path(tmp) / destination.name
        candidate.mkdir()
        for name in entries:
            source = staging / name
            if source.is_symlink() or not source.is_file():
                raise ValueError(f"缺少发布文件或文件类型无效：{name}")
            shutil.copyfile(source, candidate / name)
        _verify_artifacts(candidate, prefix, version, build, aapt, codesign)
        for name in entries:
            check_artifact(candidate / name)
        sums = {name: _sha256(candidate / name) for name in entries}
        (candidate / "SHA256SUMS").write_text(
            _checksum_manifest(sums), encoding="utf-8",
        )

        # Compare and install under the same lock. Concurrent calls cannot
        # overwrite a delivered directory with a different build of the same ID.
        with (releases / ".publish.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            aliases = [path for path in releases.glob(f"v*-build{build}") if path != destination]
            if aliases:
                raise ValueError(f"构建号 {build} 已用于 {aliases[0].name}")
            published = os.path.lexists(destination)
            if published:
                manifest = destination / "SHA256SUMS"
                if (
                    destination.is_symlink()
                    or manifest.is_symlink()
                    or not manifest.is_file()
                    or any(
                        (destination / name).is_symlink()
                        or not (destination / name).is_file()
                        for name in entries
                    )
                ):
                    raise ValueError(f"构建号 {build} 已占用且原发布清单不完整")
                existing = {name: _sha256(destination / name) for name in entries}
                if manifest.read_text(encoding="utf-8") != _checksum_manifest(existing):
                    raise ValueError(f"构建号 {build} 的原发布目录与校验清单不一致")
                if any(existing[name] != sums[name] for name in binaries):
                    raise ValueError(f"构建号 {build} 已占用且产物不同，请增加构建号")

            # Keep the binary binding after ordinary cleanup of version folders.
            receipt = releases / ".published-builds" / f"{build}.sha256"
            binding = _checksum_manifest({name: sums[name] for name in binaries})
            if os.path.lexists(receipt):
                if receipt.is_symlink() or receipt.read_text(encoding="utf-8") != binding:
                    raise ValueError(f"构建号 {build} 已占用且产物不同，请增加构建号")
            else:
                receipt.parent.mkdir(exist_ok=True)
                draft = Path(tmp) / "receipt"
                draft.write_text(binding, encoding="utf-8")
                draft.rename(receipt)
            if published:
                return destination
            candidate.rename(destination)
    return destination


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("staging", type=Path)
    parser.add_argument("--aapt", required=True, help="Android SDK aapt path (with apksigner alongside)")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    match = re.search(
        r"^version: (\d+\.\d+\.\d+)\+([1-9][0-9]*)$",
        (root / "pubspec.yaml").read_text(encoding="utf-8"),
        re.MULTILINE,
    )
    if match is None:
        parser.exit(1, "pubspec.yaml 缺少有效的发布版本\n")
    try:
        path = publish(args.staging, root / "releases", match[1], int(match[2]), args.aapt)
    except (
        ValueError, OSError, RuntimeError, subprocess.CalledProcessError,
        zipfile.BadZipFile, KeyError,
    ) as error:
        parser.exit(1, f"无法交付发布包：{error}\n")
    print(path)


if __name__ == "__main__":
    main()
