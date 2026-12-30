// 显示偏好：字号/外观要能跨重启保持，且不能无视系统无障碍字号。
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omnipass/core/settings/display_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('字号持久化', () {
    test('默认 1.0', () async {
      expect(await DisplayPrefs.loadTextScale(), 1.0);
    });

    test('保存后能读回（特大 = 1.3）', () async {
      await DisplayPrefs.saveTextScale(1.3);
      expect(await DisplayPrefs.loadTextScale(), 1.3);
    });

    test('非法值按默认处理，不让脏数据撑坏布局', () async {
      SharedPreferences.setMockInitialValues({DisplayPrefs.textScaleKey: 9.9});
      expect(await DisplayPrefs.loadTextScale(), 1.0);
    });
  });

  group('外观持久化', () {
    test('默认浅色', () async {
      expect(await DisplayPrefs.loadThemeMode(), ThemeMode.light);
    });

    test('保存深色后能读回', () async {
      await DisplayPrefs.saveThemeMode(ThemeMode.dark);
      expect(await DisplayPrefs.loadThemeMode(), ThemeMode.dark);
    });

    test('保存自动后能读回', () async {
      await DisplayPrefs.saveThemeMode(ThemeMode.system);
      expect(await DisplayPrefs.loadThemeMode(), ThemeMode.system);
    });
  });

  group('系统字号 × 应用内字号', () {
    test('系统缩小、默认、放大与应用四档字号完整组合', () {
      for (final system in [0.75, 0.85, 1.0, 1.5, 2.0, 3.0]) {
        for (final app in DisplayPrefs.allowedScales) {
          final scaler = composeTextScaler(
            system: TextScaler.linear(system),
            appScale: app,
          );
          for (final size in [0.0, 10.0, 16.0, 32.0]) {
            expect(
              scaler.scale(size),
              closeTo(size * math.min(system * app, 2.0), 0.0001),
              reason: 'system=$system app=$app size=$size',
            );
          }
        }
      }
    });

    test('保留系统按字体大小变化的非线性缩放', () {
      final scaler = composeTextScaler(
        system: const _NonlinearScaler(),
        appScale: 0.9,
      );
      expect(scaler.scale(10), closeTo(18, .001));
      expect(scaler.scale(32), closeTo(43.2, .001));
    });

    test('默认系统字号下小号生效', () {
      final small = composeTextScaler(
        system: TextScaler.noScaling,
        appScale: 0.9,
      );
      expect(small.scale(16), closeTo(14.4, 0.001));
    });

    test('系统字号与小号相乘', () {
      final small = composeTextScaler(
        system: const TextScaler.linear(1.5),
        appScale: 0.9,
      );
      expect(small.scale(16), closeTo(21.6, 0.001));
    });

    test('系统 1.0 × 应用 1.3 = 1.3', () {
      final scaler = composeTextScaler(
        system: TextScaler.noScaling,
        appScale: 1.3,
      );
      expect(scaler.scale(10), closeTo(13.0, 0.01));
    });

    test('系统放大 1.5 也算进去（不再被覆盖）', () {
      final scaler = composeTextScaler(
        system: const TextScaler.linear(1.5),
        appScale: 1.0,
      );
      expect(scaler.scale(10), closeTo(15.0, 0.01));
    });

    test('乘积超过 2.0 时封顶，避免布局被撑爆', () {
      final scaler = composeTextScaler(
        system: const TextScaler.linear(2.0),
        appScale: 1.3,
      );
      expect(scaler.scale(10), closeTo(20.0, 0.01));
    });
  });
}

class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();
  @override
  double scale(double fontSize) => fontSize * (fontSize <= 14 ? 2.0 : 1.5);
  @override
  double get textScaleFactor => 2.0;
}
