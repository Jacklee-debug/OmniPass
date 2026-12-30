import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());
  const bytes = 2 * 1024 * 1024;
  test(
    'DATA10 JSON bytes budget checked before decode with exact boundary',
    () async {
      final doc = await service.exportToJson();
      final padded = ' ' * (bytes - utf8.encode(doc).length) + doc;
      expect(await service.importFromJson(padded), 0);
      await expectLater(
        service.importFromJson(' $padded'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('2 MiB'),
          ),
        ),
      );
    },
  );
  test('DATA10 UTF8 budget counts multibyte before decode', () async {
    await expectLater(
      service.importFromJson('中' * (bytes ~/ 3 + 1)),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('2 MiB'),
        ),
      ),
    );
  });
  test('DATA10 small deeply nested JSON denied by preflight depth', () async {
    final deep = '${'[' * 33}0${']' * 33}';
    await expectLater(
      service.importFromJson(deep),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('32'),
        ),
      ),
    );
  });
  test('DATA10 array rows budget enforced before document decode', () async {
    final rows = '[${List.filled(10001, '{}').join(',')}]';
    await expectLater(
      service.importFromJson(rows),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('10000'),
        ),
      ),
    );
  });
  test('DATA10 CSV bytes and logical rows preflight before parser', () async {
    await expectLater(
      service.importFromCsv('x' * (bytes + 1)),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('2 MiB'),
        ),
      ),
    );
    final csv =
        '名称,平台,分类,类型,余额,单位\n${List.filled(10001, 'a,p,other,other,0,u').join('\n')}';
    await expectLater(
      service.importFromCsv(csv),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('10000'),
        ),
      ),
    );
  });
  test(
    'DATA10 malformed CSV quote cannot hide row boundaries from preflight',
    () async {
      final csv = '名称,平台,分类,类型,余额,单位\nx"y,p,other,other,0,u';
      await expectLater(
        service.importFromCsv(csv),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('引号'),
          ),
        ),
      );
    },
  );
  test(
    'DATA10 quoted JSON brackets and CSV newlines do not count structure',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'brackets',
      );
      await db.customStatement('UPDATE asset_base SET remark=? WHERE id=?', [
        '${'[' * 100}\\"${']' * 100}',
        id,
      ]);
      final target = AssetService(db, currentUserId: () async => 'B');
      expect(await target.importFromJson(await service.exportToJson()), 1);
      final csv =
          '名称,平台,分类,类型,余额,单位,备注\nname,p,other,other,0,u,"${'line\n' * 10001}"';
      expect(await service.importFromCsv(csv), 1);
    },
  );
}
