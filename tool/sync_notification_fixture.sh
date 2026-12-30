#!/usr/bin/env bash
# 同步「通知私有夹具」：test/support/private_session_notifications.dart 是
# lib/services/notification_service.dart 从「/// 一条到期提醒」起的逐字副本。
# 改了 notification_service 就跑一次，否则 RF2 契约测试会失败。
set -euo pipefail
cd "$(dirname "$0")/.."
MARKER='/// 一条到期提醒'
python3 - "$MARKER" <<'PY'
import sys
marker = sys.argv[1]
prod = open('lib/services/notification_service.dart', encoding='utf-8').read()
path = 'test/support/private_session_notifications.dart'
fixture = open(path, encoding='utf-8').read()
head = fixture[:fixture.index(marker)]
tail = prod[prod.index(marker):]
open(path, 'w', encoding='utf-8').write(head + tail)
print('synced', len(tail), 'bytes')
PY
