/// Integer range that survives a portable JSON round trip.
const kPortableIntegerLimit = 9007199254740991;
const kFxMicrosPerUnit = 1000000;

BigInt roundedFxRatio(int left, int right, int divisor) {
  final denominator = BigInt.from(divisor);
  return (BigInt.from(left) * BigInt.from(right) + (denominator >> 1)) ~/
      denominator;
}

/// The user may have confirmed either side. The other side must be the
/// correctly rounded derivation at its own precision.
bool isConsistentFxPair(
  int amount,
  int base,
  int rate, {
  bool acceptLegacyRatePrecision = false,
}) {
  if (amount <= 0) return false;
  final exactRate = BigInt.from(rate);
  if (roundedFxRatio(amount, rate, kFxMicrosPerUnit) == BigInt.from(base) ||
      roundedFxRatio(base, kFxMicrosPerUnit, amount) == exactRate) {
    return true;
  }
  // Previous forms derived a four-decimal rate from the confirmed base
  // amount. Preserve that exact historical representation during exchange.
  return acceptLegacyRatePrecision &&
      roundedFxRatio(base, 10000, amount) * BigInt.from(100) == exactRate;
}

/// Parse an unsigned positive decimal at a fixed precision without a double
/// or an intermediate machine-integer overflow.
int? parsePositiveFxDecimal(String text, {required int digits}) {
  final parts = text.split('.');
  if (parts.length > 2 ||
      !RegExp(r'^[0-9]+$').hasMatch(parts.first) ||
      (parts.length == 2 &&
          (parts.last.length > digits ||
              !RegExp(r'^[0-9]+$').hasMatch(parts.last)))) {
    return null;
  }
  final whole = int.tryParse(parts.first);
  if (whole == null) return null;
  final scale = digits == 2 ? 100 : kFxMicrosPerUnit;
  if (whole > kPortableIntegerLimit ~/ scale) return null;
  final fraction = parts.length == 1
      ? 0
      : int.parse(parts.last.padRight(digits, '0'));
  final value = whole * scale + fraction;
  return value > 0 && value <= kPortableIntegerLimit ? value : null;
}

String formatExactCents(BigInt cents) {
  final absolute = cents.abs();
  final hundred = BigInt.from(100);
  return '${cents.isNegative ? '-' : ''}${absolute ~/ hundred}.'
      '${(absolute % hundred).toString().padLeft(2, '0')}';
}
