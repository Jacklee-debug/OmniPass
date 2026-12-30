import 'dart:math';

import 'package:flutter/foundation.dart';

/// Immutable, stable database-space identity. A space is one self-contained
/// account database within a single process; every database-scoped preferences
/// key is namespaced by this id so two spaces never cross-read each other's
/// session, catalog, reminder or backup state through a shared preferences
/// backend.
///
/// The id is generated, not derived from a path basename, username, merchant id
/// or object hash (those are not stable across restore/copy). A copied or
/// restored database receives a NEW id, never reuses the source's.
@immutable
final class DatabaseSpaceId {
  const DatabaseSpaceId._(this.value, {this.isLegacy = false});

  /// Opaque URL-safe id; never exposed as a path component.
  final String value;

  /// True only for the singleton legacy space that owns pre-namespace keys.
  final bool isLegacy;

  static DatabaseSpaceId generate() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return DatabaseSpaceId._(hex);
  }

  /// The single legacy space that owns pre-namespace keys. Its namespaced key
  /// is the bare key itself, so existing installs and every existing test that
  /// reads/writes the unnamespaced `current_user_id` keep working with zero
  /// migration. A generated space never reads the bare key, so it can never
  /// cross-read legacy session state.
  static final DatabaseSpaceId legacy = DatabaseSpaceId._(
    'legacy',
    isLegacy: true,
  );

  /// Namespaced preferences key for [base]. The legacy space maps to the bare
  /// key; every generated space maps to `omnipass.v2/db/<space>/<base>`.
  String key(String base) => isLegacy ? base : 'omnipass.v2/db/$value/$base';

  @override
  bool operator ==(Object other) =>
      other is DatabaseSpaceId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'DatabaseSpaceId($value)';
}

/// Immutable binding of one database space to its identity. S1 carries the
/// identity + namespaced-key helpers; later slices add the space's service
/// graph, lifecycle/admission and leases.
@immutable
final class DatabaseContext {
  const DatabaseContext(this.spaceId);

  final DatabaseSpaceId spaceId;

  /// Namespaced key for a database-scoped preference.
  String prefsKey(String base) => spaceId.key(base);
}
