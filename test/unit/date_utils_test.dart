import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/utils/date_utils.dart';

void main() {
  group('AppDateUtils', () {
    test('format returns yyyy-MM-dd', () {
      final date = DateTime(2026, 3, 15);
      expect(AppDateUtils.format(date), '2026-03-15');
    });

    test('formatDisplay returns Chinese format', () {
      final date = DateTime(2026, 3, 15);
      expect(AppDateUtils.formatDisplay(date), '2026年03月15日');
    });

    test('daysUntil returns correct days', () {
      final future = DateTime.now().add(const Duration(days: 10));
      final days = AppDateUtils.daysUntil(future);
      expect(days, greaterThanOrEqualTo(9));
      expect(days, lessThanOrEqualTo(10));
    });

    test('isExpired returns true for past dates', () {
      final past = DateTime(2020, 1, 1);
      expect(AppDateUtils.isExpired(past), true);
    });

    test('isExpired returns false for future dates', () {
      final future = DateTime(2100, 1, 1);
      expect(AppDateUtils.isExpired(future), false);
    });

    test('isExpiringSoon returns true within 30 days', () {
      final soon = DateTime.now().add(const Duration(days: 15));
      expect(AppDateUtils.isExpiringSoon(soon), true);
    });

    test('isExpiringSoon returns false beyond 30 days', () {
      final far = DateTime.now().add(const Duration(days: 60));
      expect(AppDateUtils.isExpiringSoon(far), false);
    });

    test('tryParse parses valid date', () {
      final result = AppDateUtils.tryParse('2026-03-15');
      expect(result, isNotNull);
      expect(result!.year, 2026);
    });

    test('tryParse returns null for invalid date', () {
      expect(AppDateUtils.tryParse('not-a-date'), isNull);
    });
  });
}
