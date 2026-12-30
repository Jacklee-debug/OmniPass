import 'package:csv/csv.dart';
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
  test(
    'DATA09 CSV neutralizes text formulas reversibly, preserving numeric/date cells',
    () async {
      final samples = [
        '=1+1',
        '+SUM(A1)',
        '-1+2',
        '@SUM(A1)',
        '\t=1+1',
        ' \r@x',
        "'literal",
        'normal',
      ];
      for (final name in samples) {
        final id = await service.createStoredValueAsset(
          platformId: 1,
          name: name,
          cardNumber: '-0123',
          bindingPhone: '+852123',
          remark: '\n=remark',
        );
        // Legacy/raw persisted names can retain controls even though creation trims.
        await db.customStatement(
          'UPDATE asset_base SET name = ? WHERE id = ?',
          [name, id],
        );
        await service.addItem(
          assetId: id,
          itemType: 'balance',
          name: 'balance',
          current: -25,
          expiresAt: DateTime(2040),
        );
      }
      final csv = await service.exportToCsv();
      final rows = const CsvToListConverter(
        shouldParseNumbers: false,
      ).convert(csv);
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i][1], i <= 7 ? "'${samples[i - 1]}" : 'normal');
        expect(rows[i][5], "'-0123");
        expect(rows[i][6], "'+852123");
        expect(rows[i][8], '-25.0');
        expect(rows[i][11], '2040-01-01');
        expect(rows[i][0].toString().startsWith("'"), isFalse);
      }

      expect(
        await service.importFromCsv(const ListToCsvConverter().convert(rows)),
        samples.length,
      );
      final restored = (await db.getAllAssets(
        userId: 'A',
      )).skip(samples.length).toList();
      expect(restored.map((a) => a.name), samples);
      expect(restored.map((a) => a.cardNumber), everyElement('-0123'));
      expect(restored.map((a) => a.bindingPhone), everyElement('+852123'));
      expect(restored.map((a) => a.remark), everyElement('\n=remark'));
      for (final asset in restored) {
        expect((await service.getItems(asset.id)).single.current, -25);
      }
      // Legal negative balances must not poison the next complete transfer.
      expect(await service.exportToJson(), isNotEmpty);
      rows[1][4] = 'points';
      await expectLater(
        service.importFromCsv(const ListToCsvConverter().convert(rows)),
        throwsFormatException,
      );
    },
  );
  for (final remove in [false, true]) {
    test(
      'DATA06 CSV primary uses typed zero/date removeLast=$remove',
      () async {
        final id = await service.createStoredValueAsset(
          platformId: 1,
          name: 'typed',
          initialBalance: 999,
          effectiveUntil: DateTime(2000),
        );
        final item = await service.addItem(
          assetId: id,
          itemType: 'balance',
          name: 'zero',
          current: 0,
          expiresAt: DateTime(2040),
        );
        if (remove) await service.deleteItem(item);
        final rows = const CsvToListConverter().convert(
          await service.exportToCsv(),
        );
        expect(rows[1][rows.first.indexOf('余额')], 0);
        expect(rows[1][rows.first.indexOf('到期日期')], remove ? '' : '2040-01-01');
      },
    );
  }
}
