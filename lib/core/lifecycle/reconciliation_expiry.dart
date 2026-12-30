/// Verify the date/category invariant that survives transfer across time zones.
/// The historic snapshot does not record a source zone for recomputing whether
/// a dated entry was expired at the time of the reconciliation.
void verifyReconciliationExpiry(Object? evidence) {
  const invalid = FormatException('到期类别无效');
  if (evidence is! Map) throw invalid;
  final expiry = evidence['expiry'];
  final parent = evidence['parent'];
  if (expiry is! Map ||
      expiry.length != 3 ||
      parent is! List ||
      parent.length != 1) {
    throw invalid;
  }

  bool matches(Object? row, String dateKey, Object? category) {
    if (row is! Map || !row.containsKey(dateKey)) return false;
    final date = row[dateKey];
    if (date == null) return category == 'undated';
    return date is int && (category == 'expired' || category == 'available');
  }

  if (!matches(parent.single, 'effective_until', expiry['parent'])) {
    throw invalid;
  }
  for (final key in ['items', 'batches']) {
    final source = evidence[key];
    final entries = expiry[key];
    if (source is! List || entries is! List) throw invalid;
    if (entries.length != source.length) {
      throw const FormatException('到期类别缺失');
    }
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final row = source[i];
      if (entry is! List ||
          entry.length != 2 ||
          row is! Map ||
          row['id'] is! int ||
          entry[0] != row['id'] ||
          !matches(row, 'expires_at', entry[1])) {
        throw invalid;
      }
    }
  }
}
