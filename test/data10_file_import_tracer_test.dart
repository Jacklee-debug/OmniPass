// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:math';
import 'support/temp_workspace.dart';
import 'package:crypto/crypto.dart';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('DATA10 valid whole graph above 2MiB migrates without dropping history', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final a = AssetService(db, currentUserId: () async => 'synthetic-A');
    final b = AssetService(db, currentUserId: () async => 'synthetic-B');
    final parent = await a.createPointsAsset(platformId: 1, name: '迁移📦\\"\n', initialPoints: 100);
    final replacement = await a.createPointsAsset(platformId: 1, name: 'replacement');
    // Fixture correction: createPointsAsset trims names. Preserve the original
    // newline roundtrip assertions by explicitly seeding that SQL value before
    // taking reconciliation evidence, not by changing production name rules.
    await db.customStatement('UPDATE asset_base SET name=? WHERE id=?', ['迁移📦\\"\n',parent]);
    final item = await a.addItem(assetId: parent, itemType: 'points', unit: '分', name: '归档📚', current: 2.75);
    final preview = (await a.previewPointsReconciliation(parent))!;
    await a.applyPointsReconciliation(PointsReconciliationPlan(
      operationId: 'synthetic-history', preview: preview,
      changes: [PointsReconciliationChange(itemId: item, current: 88.125)],
    ), confirmed: true);
    await db.customStatement('INSERT INTO tag (user_id,name,color) VALUES (?,?,?)', ['synthetic-A','合成标签','#abcdef']);
    final tag = (await db.customSelect('SELECT last_insert_rowid() AS id').getSingle()).read<int>('id');
    await db.customStatement('INSERT INTO asset_tag (asset_id,tag_id) VALUES (?,?)',[parent,tag]);
    await db.customStatement('INSERT INTO asset_stored_value (asset_id,replaced_by) VALUES (?,?)',[parent,replacement]);
    await db.customStatement('INSERT INTO asset_stored_value (asset_id,replaced_by) VALUES (?,?)',[replacement,replacement]);
    final doc = jsonDecode(await a.exportToJson()) as Map<String,dynamic>;
    final rows = doc['tables']['asset_base'] as List;
    final template = Map<String,dynamic>.from(rows.last);
    for (var i=0; i<1800; i++) {
      rows.add({...template, 'id': 10000+i, 'name':'synthetic-$i',
        'remark':'${'synthetic-only-' * 90}跨块📦\\"\n', 'remaining_value':1.25e-7});
    }
    final wire = jsonEncode(doc);
    final bytes = utf8.encode(wire);
    expect(bytes.length, greaterThan(2*1024*1024));
    final archive = doc['tables']['points_reconciliation_operations'][0];
    expect(jsonDecode(archive['evidence_json']).containsKey('owner'), isFalse);
    print('DATA10_TRACER ${jsonEncode({'sourceBytes':bytes.length,'sha256':sha256.convert(bytes).toString(),'assetCount':rows.length,'largestPlannedChunk':257})}');
    // Old API's capacity rejection remains independently asserted. This exact
    // whole-graph fixture and every original success assertion are preserved.
    await expectLater(b.importFromJson(wire),throwsFormatException);
    final root=await createTestDirectory('data10-file-tracer-');
    addTearDown(() async { if(await root.exists()) await root.delete(recursive:true); });
    var largestObservedChunk=0;
    Stream<List<int>> chunks() async* {
      for(var i=0;i<bytes.length;i+=257) {
        final chunk=bytes.sublist(i,min(i+257,bytes.length));
        largestObservedChunk=max(largestObservedChunk,chunk.length);
        yield chunk;
      }
    }
    final result = await b.importFromJsonStream(chunks(),stagingRoot:root);
    final count=result.assetCount;
    expect(largestObservedChunk,257);
    expect(await root.list().toList(),isEmpty);
    expect(await b.checkFileTransfer(result.operationId),AssetFileTransferCheck.committed);
    expect(await a.checkFileTransfer(result.operationId),AssetFileTransferCheck.notFoundNeedsCheck);
    final receipt=(await db.customSelect("SELECT * FROM asset_transfer_receipts WHERE user_id='synthetic-B'").get()).single.data;
    expect(receipt['operation_id'],result.operationId);
    expect(receipt['source_digest'],sha256.convert(bytes).toString());
    expect(jsonDecode(receipt['counts_json'] as String)['asset_base'],rows.length);
    print('DATA10_FILE_RESULT ${jsonEncode({'operationId':result.operationId,'sourceBytes':bytes.length,'observedMaxChunk':largestObservedChunk,'receiptDigestMatchesExactBytes':true})}');
    expect(count, rows.length);
    final target = await db.customSelect("SELECT * FROM asset_base WHERE user_id='synthetic-B' ORDER BY id").get();
    expect(target.length, rows.length);
    expect(target.first.data['name'], '迁移📦\\"\n');
    final links = await db.customSelect("SELECT s.* FROM asset_stored_value s JOIN asset_base a ON a.id=s.asset_id WHERE a.user_id='synthetic-B' ORDER BY s.id").get();
    expect(links[0].data['replaced_by'], target[1].data['id']);
    expect(links[1].data['replaced_by'], target[1].data['id']);
    expect(target.last.data['remaining_value'], 1.25e-7);
    expect((await db.customSelect("SELECT * FROM asset_items WHERE user_id='synthetic-B'").get()).length,
      (doc['tables']['asset_items'] as List).length);
    final imported = (await db.customSelect("SELECT * FROM points_reconciliation_operations WHERE user_id='synthetic-B'").get()).single.data;
    final evidence = jsonDecode(imported['evidence_json'] as String);
    expect(evidence['owner'], 'synthetic-B');
    expect(evidence['parent'][0]['name'], '迁移📦\\"\n');
    expect(jsonDecode(imported['plan_json'] as String)['digest'], sha256.convert(utf8.encode(imported['evidence_json'] as String)).toString());
    expect((await db.customSelect("SELECT l.* FROM transaction_ledger l JOIN asset_base a ON a.id=l.asset_id WHERE a.user_id='synthetic-B'").get()).length,
      (doc['tables']['transaction_ledger'] as List).length);
    expect((await db.customSelect("SELECT t.* FROM asset_tag t JOIN asset_base a ON a.id=t.asset_id WHERE a.user_id='synthetic-B'").get()).length, 1);
  });
}
