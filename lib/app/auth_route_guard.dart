const publicAuthPaths = <String>{'/login', '/register', '/forgot-password'};

/// Returns the redirect destination for a route given the validated session.
String? authRouteRedirect(String path, {required bool isAuthenticated}) {
  final isPublicAuthRoute = publicAuthPaths.contains(path);
  if (!isAuthenticated && !isPublicAuthRoute) return '/login';
  if (isAuthenticated && isPublicAuthRoute) return '/';
  return null;
}
