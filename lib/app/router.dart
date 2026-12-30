import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'auth_route_guard.dart';
import 'providers.dart';
import '../features/shell/main_shell.dart';
import '../features/asset/presentation/asset_detail_page.dart';
import '../features/asset/presentation/add_asset_page.dart';
import '../features/settings/presentation/merchant_manage_page.dart';
import '../features/settings/presentation/catalog_reference_page.dart';
import '../features/settings/presentation/settings_center_page.dart';
import '../features/settings/presentation/about_page.dart';
import '../features/settings/presentation/item_names_manage.dart';
import '../features/settings/presentation/merchant_category_page.dart';
import '../features/settings/presentation/equity_catalog_manage.dart';
import '../features/notification/presentation/notification_page.dart';
import '../features/auth/presentation/login_page.dart';
import '../features/auth/presentation/register_page.dart';
import '../features/auth/presentation/forgot_password_page.dart';
import '../features/auth/presentation/profile_page.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>();

class AuthStateNotifier extends StateNotifier<bool> {
  AuthStateNotifier() : super(false);
  void setAuthenticated(bool value) { state = value; }
}

final authStateProvider = StateNotifierProvider<AuthStateNotifier, bool>((ref) {
  return AuthStateNotifier();
});

/// 冷启动只尝试一次免密恢复，避免每次重定向都读钥匙串。
bool _rememberedSessionTried = false;

class _RouterRefreshNotifier extends ChangeNotifier {
  void refresh() => notifyListeners();
}

final appRouterProvider = Provider<GoRouter>((ref) {
  final refreshNotifier = _RouterRefreshNotifier();
  ref.listen<bool>(authStateProvider, (_, __) => refreshNotifier.refresh());

  final router = GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/login',
    refreshListenable: refreshNotifier,
    redirect: (context, state) async {
      var isAuthenticated = false;
      try {
        final session = ref.read(sessionManagerProvider);
        var user = await session.getCurrentUser();
        if (user == null && !_rememberedSessionTried) {
          _rememberedSessionTried = true;
          await session.tryRememberedSession();
          user = await session.getCurrentUser();
        }
        isAuthenticated = user != null;
      } catch (_) {
        // Fail closed if the local session cannot be validated.
        isAuthenticated = false;
      }
      return authRouteRedirect(
        state.uri.path,
        isAuthenticated: isAuthenticated,
      );
    },
    routes: [
      GoRoute(path: '/login', builder: (context, state) => const LoginPage()),
      GoRoute(path: '/register', builder: (context, state) => const RegisterPage()),
      GoRoute(path: '/forgot-password', builder: (context, state) => const ForgotPasswordPage()),
      ShellRoute(
        builder: (context, state, child) => child,
        routes: [
          // 四个主 Tab 共用一个 PageView（可滑动切换），只是初始页不同。
          GoRoute(
            path: '/',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: MainShell()),
          ),
          GoRoute(
            path: '/assets',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: MainShell(initialIndex: 1)),
          ),
          GoRoute(
            path: '/statistics',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: MainShell(initialIndex: 2)),
          ),
          GoRoute(
            path: '/settings',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: MainShell(initialIndex: 3)),
          ),
          GoRoute(
            path: '/profile',
            builder: (context, state) => const ProfilePage(),
          ),
          GoRoute(
            path: '/asset/:id',
            builder: (context, state) =>
                AssetDetailPage(assetId: int.parse(state.pathParameters['id']!)),
          ),
          GoRoute(
            path: '/add-asset',
            builder: (context, state) => const AddAssetPage(),
          ),
          GoRoute(
            path: '/platform-manage',
            builder: (context, state) => const MerchantManagePage(),
          ),
          GoRoute(
            path: '/catalog',
            builder: (context, state) => const CatalogReferencePage(),
          ),
          GoRoute(
            path: '/settings-center',
            builder: (context, state) => SettingsCenterPage(
              section:SettingsSection.values.asNameMap()[state.uri.queryParameters['section']],
            ),
          ),
          GoRoute(
            path: '/about',
            builder: (context, state) => const AboutPage(),
          ),
          GoRoute(
            path: '/equity-types',
            builder: (context, state) => const EquityTypeDocPage(),
          ),
          GoRoute(
            path: '/item-names',
            builder: (context, state) => const ItemNamesManagePage(),
          ),
          GoRoute(
            path: '/merchant-categories',
            builder: (context, state) => const MerchantCategoryManagePage(),
          ),
          GoRoute(
            path: '/equity-merchant-categories',
            builder: (context, state) => const MerchantManagePage(
                openCategoriesOnInit: true),
          ),
          GoRoute(
            path: '/equity-varieties',
            builder: (context, state) => const EquityVarietyPage(),
          ),
          GoRoute(
            path: '/notifications',
            builder: (context, state) => const NotificationPage(),
          ),
        ],
      ),
    ],
  );
  ref.onDispose(() {
    router.dispose();
    refreshNotifier.dispose();
  });
  return router;
});
