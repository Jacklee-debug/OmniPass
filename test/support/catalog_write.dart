import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

/// Fixture migration uses the real owned transaction, never a bare prefs bypass.
Future<void> saveCatalogFixture(
  AppDatabase database,
  int id,
  String name,
  Map<String, List<EquityItemTemplate>> templates, {
  String? previousName,
  required Map<int, String> knownMerchants,
  bool adoptLegacy = false,
  String? owner,
}) =>
    EquityCatalogService(
      currentUserId: owner == null ? null : () async => owner,
    ).runMerchantCatalogWrite(
      database,
      (writer) => writer.save(
        id,
        name,
        templates,
        previousName: previousName,
        knownMerchants: knownMerchants,
        adoptLegacy: adoptLegacy,
      ),
    );
