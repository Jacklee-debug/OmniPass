"""Offline release privacy checks. Inspect the final bytes without rewriting signatures."""
import hashlib
import re
import sys
import zipfile
from pathlib import Path

# Build roots in a disposable /tmp directory are allowed. Personal home and
# macOS user-specific temporary paths are never valid for public distribution.
PERSONAL = re.compile(rb'(?i)(?:(?:/Users/|/home/(?<!features/home/))[^/\x00\r\n]{1,200}/|'
                      rb'[a-z]:[\\/]Users[\\/][^\\/\x00\r\n]{1,200}[\\/]|'
                      rb'/var/folders/[^/\x00]{1,8}/[^/\x00]{6,80}/)')
PRIVATE = re.compile(rb'-----BEGIN (?:[A-Z ]+)?PRIVATE KEY-----')
FORBIDDEN = re.compile(r'(?i)(?:^|/)(?:\.git|_keystore|backups|\.env)(?:/|$)|'
                       r'(?:^|/)(?:key\.properties|\.omnipass-contact\.json|omnipass_[^/]*\.(?:csv|json))$'
                       r'|\.(?:jks|p12|pfx|pem|keystore|db|sqlite3?)$')


# Flutter embeds Dart documentation in the VM and debug kernel. Exempt only
# the 48 bytes beginning at a path in a verified upstream comment. Hashes
# change with upstream edits and must be reviewed again on SDK upgrades.
DOC_EXAMPLES = {
    '178fd1f3d6afa3898885cf18c20026c9276152c68423e6a655fa2a4c5585694a',  # dart:core Uri line 64
    'e82506ecd519a724200d93c65c3529736a9b8b621bef9201219ecaaacd2dc40a',  # dart:core Uri line 65
    'd6069ec7be0ed285e1564cb9795af8067fbe7fb8c746563439142e32cb05f583',  # dart:core Uri line 68
    '5ff224aa9bfb4b3036b3ea9b3e54f4871701a1e202570cd36e1419cbad31cdcd',  # dart:core Uri line 69
    '6d3f65ffce84ec42263368c953cfe4b2b5643fdb196d55de6684d83e052ba214',  # dart:core Uri line 77
    '334cc9b0b01e4940f847bf200839fb48ce31043db554b9a1c2dc884babf9d0ac',  # dart:core Uri line 78
    'c296e312303918b2788c6a894c804fefce3c47a3a25726d3bc89e0c536633f30',  # go_router route.dart line 77
    'e8500acc4b77defd0da393fc68e53a05796478e51361cad98a67ba419fe5a235',  # stack_trace frame.dart line 10
    '867390b37a46b65bbbe813e587ae503fb2ecca824472de16a83b2f951d8fa885',  # stack_trace frame.dart line 11
    '0006d80d6c7a51e41033256a93c98f0d04b1bd5f0d197c4e3268db5d27c7a8d6',  # stack_trace frame.dart line 12
    'abd9eb8143395f9da2fd3d5466d0ae4837de344340f960e80f7cddddce67bf95',  # stack_trace frame.dart line 107
}


def personal_path(name, data, limit):
    # Still inspect every other occurrence in that same binary.
    engine = name.rsplit('/', 1)[-1] in (
        'libflutter.so', 'FlutterMacOS', 'isolate_snapshot_data', 'kernel_blob.bin',
    )
    for match in PERSONAL.finditer(data):
        start = match.start()
        if start >= limit:
            break  # lookahead is checked in the next block
        if engine and hashlib.sha256(data[start:start + 48]).hexdigest() in DOC_EXAMPLES:
            continue
        return True
    return False


def inspect(name, stream):
    if FORBIDDEN.search(name.replace('\\', '/')) or PERSONAL.search(name.encode()):
        raise ValueError('交付物含私有文件')
    block = stream.read(1 << 20)
    if block.startswith(b'SQLite format 3\x00'):
        raise ValueError('交付物含数据库')
    while block:
        following = stream.read(1 << 20)
        data = block + following[:512]
        if personal_path(name, data, len(block)) or PRIVATE.search(data):
            raise ValueError('交付物含个人构建路径或私密数据')
        block = following


def check_artifact(path):
    if path.is_symlink():
        raise ValueError('拒绝检查外部链接')
    if path.is_dir():
        for p in path.rglob('*'):
            if not p.is_symlink() and p.is_file():
                with p.open('rb') as stream:
                    inspect(p.relative_to(path).as_posix(), stream)
    elif zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as package:
            for member in package.infolist():
                with package.open(member) as stream:
                    inspect(member.filename, stream)
    else:
        with path.open('rb') as stream:
            inspect(path.name, stream)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit('usage: python3 tool/artifact_guard.py PATH ...')
    for index, arg in enumerate(sys.argv[1:], 1):
        try:
            check_artifact(Path(arg))
        except (OSError, ValueError, zipfile.BadZipFile, RuntimeError):
            raise SystemExit(f'第 {index} 个交付物未通过隐私检查，已阻止分发。') from None
    print('交付物隐私检查通过')
