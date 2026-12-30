// 截屏保护开关：默认关闭，开启后下发到原生层并持久化。
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omnipass/core/security/capture_guard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('omnipass/secure_screen');

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => null);
    await CaptureGuard.apply(false);
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('默认关闭：启动时下发 enabled=false', () async {
    final calls = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.arguments);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    expect(await CaptureGuard.isEnabled(), isFalse);
    await CaptureGuard.applyOnStartup();
    expect(calls, [
      {'enabled': false},
    ]);
  });

  test('开启后落盘并下发 enabled=true，重启后仍生效', () async {
    final calls = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.arguments);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await CaptureGuard.setEnabled(true);
    expect(calls.last, {'enabled': true});
    expect(
      (await SharedPreferences.getInstance()).getBool(CaptureGuard.prefsKey),
      isTrue,
    );

    calls.clear();
    await CaptureGuard.applyOnStartup();
    expect(calls, [
      {'enabled': true},
    ]);
  });

  test('关闭后清除标记并下发 enabled=false', () async {
    await CaptureGuard.setEnabled(true);
    await CaptureGuard.setEnabled(false);

    expect(
      (await SharedPreferences.getInstance()).getBool(CaptureGuard.prefsKey),
      isNull,
    );
    expect(await CaptureGuard.isEnabled(), isFalse);
  });

  test('平台通道不可用时拒绝启用且不保存成功状态', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'unavailable');
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await expectLater(
      CaptureGuard.setEnabled(true),
      throwsA(isA<PlatformException>()),
    );
    expect(await CaptureGuard.isEnabled(), isFalse);
    expect(
      (await SharedPreferences.getInstance()).getBool(CaptureGuard.prefsKey),
      isNull,
    );
  });
  test('启动启用失败显示关闭，保留偏好并允许重试', () async {
    SharedPreferences.setMockInitialValues({CaptureGuard.prefsKey: true});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'unavailable');
    });
    await expectLater(CaptureGuard.applyOnStartup(), completes);
    expect(await CaptureGuard.isEnabled(), isFalse);
    expect(
      (await SharedPreferences.getInstance()).getBool(CaptureGuard.prefsKey),
      isTrue,
    );
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    await CaptureGuard.setEnabled(true);
    expect(await CaptureGuard.isEnabled(), isTrue);
  });

  test('关闭失败保持已确认的开启状态', () async {
    await CaptureGuard.setEnabled(true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(code: 'unavailable');
        });
    await expectLater(
      CaptureGuard.setEnabled(false),
      throwsA(isA<PlatformException>()),
    );
    expect(await CaptureGuard.isEnabled(), isTrue);
    expect(
      (await SharedPreferences.getInstance()).getBool(CaptureGuard.prefsKey),
      isTrue,
    );
  });
  test('macOS 支持尽力而为的保护：通道成功即生效', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          calls++;
          return null;
        });
    expect(CaptureGuard.isSupported, isTrue);
    expect(CaptureGuard.isBestEffortOnly, isTrue, reason: 'macOS 挡不住系统截图');

    await CaptureGuard.setEnabled(true);
    expect(await CaptureGuard.isEnabled(), isTrue);
    expect(calls, 1);
    expect(
      (await SharedPreferences.getInstance()).getBool(CaptureGuard.prefsKey),
      isTrue,
    );
  });

  test('macOS 启动按已存设置应用，不清除用户选择', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({CaptureGuard.prefsKey: true});
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          calls++;
          return null;
        });
    await CaptureGuard.applyOnStartup();
    expect(await CaptureGuard.isEnabled(), isTrue);
    expect(calls, 1);
    expect(
      (await SharedPreferences.getInstance()).getBool(CaptureGuard.prefsKey),
      isTrue,
    );
  });

  test('iOS 等其它平台仍明确不支持', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(CaptureGuard.isSupported, isFalse);
    expect(CaptureGuard.isBestEffortOnly, isFalse);
    await expectLater(CaptureGuard.setEnabled(true), throwsUnsupportedError);
  });
}
