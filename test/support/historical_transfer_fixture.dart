/// Shape a current test fixture as historical on-wire business data.
void useHistoricalTransferSchema(Map<String, dynamic> document, int schema) {
  final tables = document['tables'] as Map;
  document['schemaVersion'] = schema;
  if (schema < 14) tables.remove('points_reconciliation_operations');
  const additions = {
    13: {
      'asset_base': ['items_authoritative'],
    },
    18: {
      'asset_subscription': ['agreed_price_cents'],
      'transaction_ledger': [
        'paid_amount_cents',
        'paid_currency',
        'cash_direction',
      ],
    },
    19: {
      'merchants': [
        'contact_name',
        'contact_email',
        'address',
        'service_hours',
      ],
    },
    20: {
      'transaction_ledger': ['paid_base_cents', 'fx_rate_micros'],
    },
    21: {
      'asset_items': ['term_inherited'],
    },
    23: {
      'asset_subscription': ['agreed_currency'],
      'asset_points': ['legacy_source'],
    },
    22: {
      'merchants': ['region'],
    },
  };
  for (final addition in additions.entries) {
    if (schema >= addition.key) continue;
    for (final table in addition.value.entries) {
      for (final row in tables[table.key] as List) {
        for (final column in table.value) {
          (row as Map).remove(column);
        }
      }
    }
  }
}
