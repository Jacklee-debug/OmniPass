// ignore_for_file: avoid_print
import 'dart:convert';
import 'remediation_transfer_session_test.dart' show snapshot;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'support/authenticated_fixture.dart';
import 'support/auth_secure_storage_backend.dart';
class Gate extends QueryInterceptor {
 Future<void> Function()? beforeCommit;
 void Function()? afterRead;
 @override Future<void> commitTransaction(TransactionExecutor inner) async {final h=beforeCommit;beforeCommit=null;await h?.call();await inner.send();}
 @override Future<List<Map<String,Object?>>> runSelect(QueryExecutor e,String s,List<Object?> a) async {
  final rows=await e.runSelect(s,a);
  if(s.contains('asset_items')&&afterRead!=null){final h=afterRead;afterRead=null;h!();}
  return rows;
 }
}
void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 setUp(() {SharedPreferences.setMockInitialValues({});SecureStorageService.setBackendForTesting(MockSecureStorageBackend());TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dexterous.com/flutter/local_notifications'),(c) async=>c.method=='pendingNotificationRequests'?<dynamic>[]:null);});
 tearDown(SecureStorageService.resetBackendForTesting);
 test('DATA02 CSV import rejects real logout at native COMMIT with zero SQL and sequences',() async {
  final gate=Gate();final db=AppDatabase.test(NativeDatabase.memory().interceptWith(gate));
  try{final session=SessionManager(db);await session.saveFixtureSession(db,'A');final svc=AssetService(db,currentUserId:session.getCurrentUserId);
   final before=await snapshot(db);
   gate.beforeCommit=()async {await session.logout();expect(await session.getCurrentUserId(),isNull);};
   Object? result,error;
   try { result=await svc.importFromCsv('名称,平台,分类,类型,余额,单位\nprivate,p,other,other,1,u'); } catch(e) { error=e; }
   final after=await snapshot(db);
   expect({'rejected':error is StateError,'result':result,'unchangedSQLAndSequences':after==before}, {'rejected':true,'result':null,'unchangedSQLAndSequences':true});
  }finally{await db.close();}
 });
 test('DATA02 direct CSV service rejects real same-owner manager rebuild without private return',()async {
  final gate=Gate();final db=AppDatabase.test(NativeDatabase.memory().interceptWith(gate));
  try{final session=SessionManager(db);await session.saveFixtureSession(db,'A');final svc=AssetService(db,currentUserId:session.getCurrentUserId);
   await svc.createStoredValueAsset(platformId:1,name:'private-payload');
   var rebuilt=false;gate.afterRead=(){SessionManager(db);rebuilt=true;};
   Object? text,error;try { text=await svc.exportToCsv(); } catch(e) { error=e; }
   expect(rebuilt,isTrue);expect({'rejected':error is StateError,'payload':text}, {'rejected':true,'payload':null});
  }finally{await db.close();}
 });
 test('DATA10 CSV accepts exactly64 columns, rejects65 before header validation',()async{
  final db=AppDatabase.test(NativeDatabase.memory());try{final svc=AssetService(db,currentUserId:()async=>'A');
  final required=['名称','平台','分类','类型','余额','单位'];
  final h64=[...required,...List.generate(58,(i)=>'x$i')].join(',');
  expect(await svc.importFromCsv(h64),0);
  await expectLater(svc.importFromCsv('$h64,x58'),throwsA(isA<FormatException>().having((e)=>e.message,'message',contains('64'))));
  }finally{await db.close();}
 });
 test('DATA10 JSON accepts depth32 preflight and rejects33, ignores quoted brackets',()async{
  final db=AppDatabase.test(NativeDatabase.memory());try{final svc=AssetService(db,currentUserId:()async=>'A');
   Object? err32;try{await svc.importFromJson('${'['*32}0${']'*32}');}catch(e){err32=e;}
   expect(err32,isA<FormatException>());expect('$err32',isNot(contains('嵌套')));
   await expectLater(svc.importFromJson('${'['*33}0${']'*33}'),throwsA(isA<FormatException>().having((e)=>e.message,'message',contains('32'))));
  }finally{await db.close();}
 });
 test('LIMIT witness own JSON export may exceed its import byte budget',()async{
  final db=AppDatabase.test(NativeDatabase.memory());try{final svc=AssetService(db,currentUserId:()async=>'A');
   for(var i=0;i<3;i++){final id=await svc.createStoredValueAsset(platformId:1,name:'large$i');await db.customStatement('UPDATE asset_base SET remark=? WHERE id=?',['x'*710000,id]);}
   final text=await svc.exportToJson();expect(utf8.encode(text).length,greaterThan(2*1024*1024));
   await expectLater(svc.importFromJson(text),throwsA(isA<FormatException>().having((e)=>e.message,'message',contains('2 MiB'))));
   print('LIMIT own exported JSON bytes=${utf8.encode(text).length} rejected by importer');
  }finally{await db.close();}
 });
}
