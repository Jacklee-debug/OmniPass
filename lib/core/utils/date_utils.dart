import 'package:clock/clock.dart';
import 'package:intl/intl.dart';

class AppDateUtils {
  AppDateUtils._();

  static final _dateFormat = DateFormat('yyyy-MM-dd');
  static final _displayFormat = DateFormat('yyyy年MM月dd日');
  static final _shortFormat = DateFormat('MM/dd');

  static DateTime now() => clock.now();

  static String format(DateTime date) => _dateFormat.format(date);
  static String formatDisplay(DateTime date) => _displayFormat.format(date);
  static String formatShort(DateTime date) => _shortFormat.format(date);

  static DateTime? tryParse(String text) {
    try {
      return DateTime.parse(text);
    } catch (_) {
      return null;
    }
  }

  static int daysUntil(DateTime date) => calendarDaysUntil(date, now());

  static bool isExpired(DateTime date) => isExpiredAtDayEnd(date, now());

  /// 到期日当天 24:00 之后才算过期（当天全天仍可用）。
  static bool isExpiredAtDayEnd(DateTime expireAt, DateTime now) =>
      !now.isBefore(DateTime(expireAt.year, expireAt.month, expireAt.day + 1));

  static int calendarDaysUntil(DateTime date, DateTime now) => DateTime.utc(
    date.year,
    date.month,
    date.day,
  ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;

  static DateTime renewalBase(DateTime? expiry, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final previous = expiry == null
        ? today
        : DateTime(expiry.year, expiry.month, expiry.day);
    return previous.isBefore(today) ? today : previous;
  }

  static DateTime addCalendarMonths(DateTime date, int months) {
    final first = DateTime(date.year, date.month + months);
    final lastDay = DateTime(first.year, first.month + 1, 0).day;
    return DateTime(
      first.year,
      first.month,
      date.day > lastDay ? lastDay : date.day,
    );
  }

  static bool isExpiringSoon(DateTime date, {int days = 30}) {
    final diff = daysUntil(date);
    return diff >= 0 && diff <= days;
  }
}
