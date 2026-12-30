// QA 数据目录覆盖：只在非 release 构建生效，release 恒为 null。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/qa_data_dir.dart';

void main() {
  test('未设置环境变量时返回 null（走真实 Documents 路径）', () {
    expect(Platform.environment['OMNIPASS_QA_DATA_DIR'], isNull);
    expect(qaDataDirOverride(), isNull);
  });
}
