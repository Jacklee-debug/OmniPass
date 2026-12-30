sealed class AppException implements Exception {
  final String message;
  final String? details;
  const AppException(this.message, {this.details});

  @override
  String toString() => 'AppException: $message${details != null ? ' ($details)' : ''}';
}

class DatabaseException extends AppException {
  const DatabaseException(super.message, {super.details});
}

class OCRException extends AppException {
  const OCRException(super.message, {super.details});
}

class SecurityException extends AppException {
  const SecurityException(super.message, {super.details});
}

class ValidationException extends AppException {
  const ValidationException(super.message, {super.details});
}

class AuthException extends AppException {
  const AuthException(super.message, {super.details});
}

class NotFoundException extends AppException {
  const NotFoundException(super.message, {super.details});
}
