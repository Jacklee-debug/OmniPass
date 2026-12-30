import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/auth_route_guard.dart';

void main() {
  group('auth route guard', () {
    test('redirects private deep links to login without a valid session', () {
      expect(authRouteRedirect('/asset/42', isAuthenticated: false), '/login');
      expect(authRouteRedirect('/profile', isAuthenticated: false), '/login');
    });

    test('allows only authentication routes before login', () {
      for (final path in ['/login', '/register', '/forgot-password']) {
        expect(authRouteRedirect(path, isAuthenticated: false), isNull);
      }
    });

    test('sends authenticated users away from authentication screens', () {
      for (final path in ['/login', '/register', '/forgot-password']) {
        expect(authRouteRedirect(path, isAuthenticated: true), '/');
      }
      expect(authRouteRedirect('/asset/42', isAuthenticated: true), isNull);
    });
  });
}
