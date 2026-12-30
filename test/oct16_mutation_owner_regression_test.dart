import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';

class _CommitObservation extends QueryInterceptor {
  void Function()? beforeCommit;
  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    beforeCommit?.call();
    await inner.send();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _CommitObservation commits;
  setUp(() async {
    commits = _CommitObservation();
    db = AppDatabase.test(NativeDatabase.memory().interceptWith(commits));
    await db.customSelect('SELECT 1').get();
  });
  tearDown(() => db.close());

  Future<List<Map<String, Object?>>> snapshot() async {
    final tables = (await db.customSelect(
      "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
    ).get()).map((r) => r.read<String>('name'));
    final rows = <Map<String, Object?>>[];
    for (final name in tables) {
      rows.add({'table': name, 'rows': (await db.customSelect(
        'SELECT * FROM "$name" ORDER BY rowid',
      ).get()).map((r) => r.data).toList()});
    }
    return rows;
  }

  for (final replacement in <String?>['B', null, '']) {
    test('creation rejects changed transaction owner $replacement with zero rows', () async {
      var calls = 0;
      final service = AssetService(db, currentUserId: () async =>
        ++calls == 1 ? 'A' : replacement);
      final before = await snapshot();
      await expectLater(service.createStoredValueAsset(
        platformId: 1, name: 'must-not-persist', initialBalance: 50,
      ), replacement == null || replacement.isEmpty
          ? throwsStateError
          : throwsA(isA<ExpiredBusinessIntent>()));
      expect(calls, 2);
      expect(await snapshot(), before);
    });
  }

  test('second same-owner resolver invalidation cannot rebaseline admission epoch', () async {
    var calls = 0;
    final service = AssetService(db, currentUserId: () async {
      if (++calls == 2) SessionNotificationAction.invalidate();
      return 'A';
    });
    final before = await snapshot();
    await expectLater(service.createStoredValueAsset(
      platformId: 1, name: 'expired',
    ), throwsA(isA<ExpiredBusinessIntent>()));
    expect(calls, 2);
    expect(await snapshot(), before);
  });

  test('stable owner is rechecked before action and never resolved at native COMMIT', () async {
    var calls = 0;
    var committing = false;
    commits.beforeCommit = () => committing = true;
    final service = AssetService(db, currentUserId: () async {
      expect(committing, isFalse, reason: 'native admission may not execute resolver callbacks');
      calls++;
      return 'A';
    });
    final id = await service.createStoredValueAsset(
      platformId: 1, name: 'permitted', initialBalance: 50,
    );
    expect(committing, isTrue);
    expect(calls, 2);
    expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 50);
  });
}
