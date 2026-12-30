import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings/display_prefs.dart';
import 'router.dart';
import 'theme.dart';

final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.light);

/// 全局字体缩放（界面设置：字体大小 0.9/1.0/1.15/1.3）。
final textScaleProvider = StateProvider<double>((ref) => 1.0);

class OmniPassApp extends ConsumerWidget {
  const OmniPassApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final textScale = ref.watch(textScaleProvider);

    return MaterialApp.router(
      title: 'OmniPass',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: router,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          // 系统字号 × 应用内字号，上限 2.0：既不无视无障碍设置，也不撑爆布局。
          data: media.copyWith(
            textScaler: composeTextScaler(
              system: media.textScaler,
              appScale: textScale,
            ),
          ),
          child: child!,
        );
      },
    );
  }
}
