"""Check tracked, staged and untracked source, or a plain distribution tree.

Never print a matching line, file contents, third party output, or an exception
containing input. Run Gitleaks separately in CI before tools or tests execute.
"""
from pathlib import Path
import argparse
import json
import os
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
# In a ZIP checkout only generated tool paths are absent from the source set.
GENERATED = ('.git', '.dart_tool', 'build', 'ios/Pods', 'macos/Pods',
             'ios/.symlinks', 'macos/Flutter/ephemeral', 'ios/Flutter/ephemeral',
             'windows/flutter/ephemeral', 'android/.gradle', 'android/.kotlin',
             'android/app/.cxx', 'android/app/build')
FORBIDDEN = re.compile(
    r'(?i)(?:^|/)(?:_keystore|omnipass_exports|omnipass_backups|backups|releases|build-kits)/'
    r'|(?:^|/)(?:\.env(?:\..+)?|\.omnipass-contact\.json|key\.properties|keystore-password\.txt|'
    r'omnipass_[^/]*\.(?:json|csv)|notif-debug[^/]*\.log)$'
    r'|\.(?:db|sqlite3?)(?:$|-wal$|-shm$|-journal$|\.(?:restore|migrated-|encrypted|premigration|plain).*|\.tmp$)'
    r'|\.(?:jks|keystore|pem|p12|pfx|mobileprovision|apk|aab|ipa|bundle)$')
CREDENTIAL = re.compile(
    r"""(?ix)(?<![\w.])["']?(password|passwd|secret|api[_-]?key|(?:access[_-]?|auth[_-]?|refresh[_-]?)?token|
    client[_-]?secret|private[_-]?key|storepassword|keypassword)["']?\s*[:=]\s*
    (?:(['"])([^'"\r\n]+)\2|([^\s\#,'"\]}]+))""")
TOKEN = re.compile(r'-----BEGIN (?:[A-Z ]+)?PRIVATE KEY-----|(?:gh[pousr]_|github_pat_|glpat-|sk-proj-|'
                   r'xox[baprs]-|AKIA|ASIA|AIza)[A-Za-z\d._-]{16,}|https?://[^/\s:@]+:[^/\s@]+@')
# Allow reserved fixture domains and Apple's @2x.png image naming convention.
CONTACT = re.compile(
    r'(?i)\b[\w.+-]+@(?!(?:example\.(?:test|org|com)|[\w.-]+\.test|[123]x\.png)\b)'
    r'[\w.-]+\.[a-z]{2,}\b')
HOME_PATH = re.compile(
    r'(?i)(?:/Users/[\w.-]+/|/var/folders/[a-z0-9]{2}/|[a-z]:[\\/]Users[\\/][\w .-]+[\\/])')

# Only previously reviewed literal values in Dart tests are exempt. An entire
# directory, line with a UI hint, or comment must never suppress detection.
FIXTURES = {
    'secret123', 'fixture-password', 'old-password', 'test-password', 'original123',
    'old-$suffix', 'different-password', 'test-only-$suffix', 'wrong-password',
    'older-password', 'test-only-123', 'new-user-password', 'new-password',
    'synthetic-api-key-for-audit', 'synthetic-password', 'temporary-password',
}


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT, stderr=subprocess.DEVNULL)


def paths():
    if (ROOT / '.git').exists():
        # A secret staged and then removed from disk is still in the index.
        for field in git('ls-files', '-z', '--cached', '--others', '--exclude-standard').split(b'\0'):
            if field:
                p = ROOT / os.fsdecode(field)
                if p.is_symlink() or not p.resolve().is_relative_to(ROOT):
                    raise ValueError('unsupported path')
                if p.exists():
                    yield p.relative_to(ROOT).as_posix(), p.read_bytes()
        for field in git('diff', '--cached', '--name-only', '--diff-filter=ACMRT', '-z').split(b'\0'):
            if field:
                name = os.fsdecode(field)
                yield name, git('show', ':' + name)
        return

    def failed(error):
        raise error
    for directory, dirs, files in os.walk(ROOT, onerror=failed):
        base = Path(directory)
        dirs[:] = [d for d in dirs if (base / d).relative_to(ROOT).as_posix() not in GENERATED]
        if any((base / d).is_symlink() for d in dirs):
            raise ValueError('unexpected symlink')
        for f in files:
            p = base / f
            if not p.is_file() or p.is_symlink():
                raise ValueError('unexpected file')
            yield p.relative_to(ROOT).as_posix(), p.read_bytes()


def violations(name, raw, public):
    if FORBIDDEN.search(name) and Path(name).name != '.env.example':
        yield 0, 'private-file'
    if b'\0' in raw and not raw.startswith((b'\xff\xfe', b'\xfe\xff')):
        if raw.startswith(b'SQLite format 3\0') or b'PRIVATE KEY-----' in raw:
            yield 0, 'private-binary'
        return
    encoding = 'utf-16' if raw.startswith((b'\xff\xfe', b'\xfe\xff')) else 'utf-8-sig'
    data = raw.decode(encoding, errors='replace')
    config = name.lower().endswith(('.env', '.yaml', '.yml', '.toml', '.properties', '.ini', '.cfg', '.txt'))
    for num, line in enumerate(data.splitlines(), 1):
        # Historical private records stay intact. Public candidates check every document.
        if public or not name.startswith('docs/'):
            if CONTACT.search(line) or HOME_PATH.search(line):
                yield num, 'contact-or-home-path'
        if TOKEN.search(line):
            yield num, 'key-or-token'
        for m in CREDENTIAL.finditer(line):
            value = m[3] or m[4]
            if not m[3] and (not config or value.startswith('$') or value in ('null', '~', '|', '>')):
                continue
            if value in FIXTURES and name.endswith('.dart') and name.startswith(('test/', 'docs/审计/')):
                continue
            if name == 'lib/services/asset_credential_service.dart' and value in ('密码', 'API Key'):
                continue
            if name == 'tool/verify_test.py' and value == 'fixture-not-a-credential':
                continue
            if (name == 'docs/设计/账户/build92评审/账户设计预览.html' and
                    value == '个人资料和登录与隐私共用同一份改密表单。修改当前 OmniPass 账户的登录密码。'):
                continue
            if value == 'example' and line.strip().startswith('final hintText = "password = '):
                continue
            yield num, 'credential-literal'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--public', action='store_true', help='also check personal information in documentation')
    args = parser.parse_args()
    bad = False
    if not (ROOT / 'lib').is_dir():
        raise OSError('missing source')
    for name, data in paths():
        for number, rule in violations(name, data, args.public):
            print(f'{json.dumps(name, ensure_ascii=False)}:{number} [{rule}]')
            bad = True
    return int(bad)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.SubprocessError):
        print('Source scan failed. Check file access and Git index.', file=sys.stderr)
        sys.exit(2)
