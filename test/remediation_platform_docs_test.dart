import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/item_types.dart';

String text(String name) {
  final root = Platform.environment['OMNIPASS_DOCS_ROOT'] ?? '.';
  return File('$root/$name').readAsStringSync();
}

void main() {
  test('数据库字段表逐项覆盖现行条目类型和使用额度单位', () {
    final section = text(
      'docs/架构/DATABASE.md',
    ).split('## 三、条目类型与字段语义').last.split('\n## ').first;
    final rows = section
        .split('\n')
        .where((line) => line.startsWith('|'))
        .map((line) => line.split('|').map((cell) => cell.trim()).toList())
        .where((cells) => cells.length == 7 && cells[2].startsWith('`'))
        .toList();
    expect(
      rows.map((row) => (row[1], row[2])),
      unorderedEquals(kItemTypes.map((type) => (type.label, '`${type.id}`'))),
    );
    final quota = rows.singleWhere((row) => row[2] == '`usage_quota`');
    expect(quota[3], contains('初始额度'));
    expect(quota[4], contains('当前可用量'));
    for (final unit in quotaUnits) {
      expect(quota[5], contains('`$unit`'));
    }
  });

  test(
    'SURF-06 current README and freeze agree on candidate schema 16 and failed audit',
    () {
      final readme = text('README.md');
      final freeze = text('docs/架构冻结.md').split('## 1. 历史冻结').first;
      expect(
        text('lib/database/app_database.dart'),
        contains('schemaVersionValue = 23;'),
      );
      expect(
        text('lib/database/app_database.dart'),
        isNot(contains('schemaVersionValue = 18;')),
      );
      // v1.0.0 起不再保留「候选/未集成」等历史措辞，只钉当前事实。
      for (final source in [readme, freeze]) {
        expect(source, contains('schema v23'));
        expect(source, contains('设备互信'));
        expect(source, contains('暂停'));
      }
      expect(readme, isNot(contains('当前数据库 **schema v14**')));
      expect(readme, isNot(contains('当前数据库 **schema v15**')));
      expect(freeze, isNot(contains('当前工作树 **schema v15**')));
      expect(freeze, isNot(contains('A10 仍待产品裁定')));
      expect(freeze, contains('PIN、应用锁、生物识别及自动锁定已'));
      expect(text('docs/审计/A10积分显式对账.md'), contains('A10 已按审计阻断整改'));
      expect(text('docs/审计/A10积分显式对账.md'), contains('仍固定为 14'));
    },
  );
  test(
    'SURF-06 build instructions preserve exact lock codegen verifier order without removed flags or PIN promise',
    () {
      for (final name in [
        'README.md',
        'docs/开发/BUILD_GUIDE.md',
        'docs/开发/DEPLOY.md',
      ]) {
        final source = text(name);
        final lock = source.indexOf('flutter pub get --enforce-lockfile');
        final codegen = source.indexOf('dart run build_runner build');
        final verifier = source.indexOf('python3 tool/verify_test.py');
        final gate = source.indexOf('./tool/verify.sh');
        expect(lock, greaterThanOrEqualTo(0), reason: name);
        expect(codegen, greaterThan(lock), reason: name);
        expect(verifier, greaterThan(codegen), reason: name);
        expect(gate, greaterThan(verifier), reason: name);
        expect(
          source,
          isNot(contains('--delete-conflicting-outputs')),
          reason: name,
        );
        expect(source, contains('远端 CI'), reason: name);
      }
      final guide = text('docs/开发/BUILD_GUIDE.md');
      expect(guide, contains('PIN/应用锁已移除'));
      expect(guide, isNot(contains('PIN 锁按设置工作')));
      expect(guide, contains('Release signing is not configured'));
    },
  );
  test(
    'SURF-06 deployment explains actual export recovery suspension and non-publication boundaries',
    () {
      final deploy = text('docs/开发/DEPLOY.md');
      expect(deploy, contains('JSON 文件'));
      expect(deploy, contains('CSV 文件及剪贴板'));
      expect(deploy, contains('恢复码'));
      expect(deploy, contains('无码老账户'));
      expect(deploy, contains('PIN/应用锁已移除'));
      expect(deploy, contains('schema v17'));
      expect(deploy, contains('schema v15'));
      expect(deploy, contains('未集成'));
      expect(deploy, contains('A10 已按审计阻断整改'));
      expect(deploy, contains('设备互信继续暂停'));
      expect(deploy, isNot(contains('CSV/JSON 导出写入系统剪贴板')));
      expect(deploy, isNot(contains('配置 PIN 与自动锁后')));
    },
  );
}
