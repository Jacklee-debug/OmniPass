part of 'app_database.dart';

const _commitAdmissionStatement = 'OMNIPASS_REQUIRE_COMMIT_ADMISSION';
final _admissionExecutors = Expando<QueryExecutor>();

/// A denial-only, process-local fence. It can advance, never be reset or granted.
final class CommitAdmissionEpoch {
  int _value = 0;
  int get value => _value;
  void invalidate() => _value++;
  CommitAdmissionLease capture(int expected) =>
      CommitAdmissionLease._(this, expected);
}

final class CommitAdmissionLease {
  CommitAdmissionLease._(this._epoch, this._expected);
  final CommitAdmissionEpoch _epoch;
  final int _expected;
}

/// Closed clock source: no user code, listeners or overridable getters at send.
/// Mutable clocks replace callback injection in isolated tests. Production uses
/// the system singleton; changing a mutable clock never changes a guard's bounds.
final class CommitAdmissionClock {
  CommitAdmissionClock._system() : _wall = null, _monotonic = null;
  CommitAdmissionClock.mutable({
    required int wallMilliseconds,
    int monotonicMilliseconds = 0,
  }) : _wall = wallMilliseconds,
       _monotonic = monotonicMilliseconds;
  static final system = CommitAdmissionClock._system();
  static final _watch = Stopwatch()..start();
  int? _wall, _monotonic;
  int get wallMilliseconds => _wall ?? DateTime.now().millisecondsSinceEpoch;
  int get monotonicMilliseconds => _monotonic ?? _watch.elapsedMilliseconds;
  set wallMilliseconds(int value) {
    if (_wall == null) throw StateError('System clock is not mutable');
    _wall = value;
  }

  set monotonicMilliseconds(int value) {
    if (_monotonic == null) throw StateError('System clock is not mutable');
    _monotonic = value;
  }

  DateTime call() => DateTime.fromMillisecondsSinceEpoch(wallMilliseconds);
}

/// Immutable half-open time interval. Null endpoints are unbounded.
final class CommitAdmissionRange {
  CommitAdmissionRange.wall(this._clock, {int? minimum, int? maximum})
    : _monotonic = false,
      _minimum = minimum,
      _maximum = maximum;
  CommitAdmissionRange.monotonic(this._clock, {int? minimum, int? maximum})
    : _monotonic = true,
      _minimum = minimum,
      _maximum = maximum;
  final CommitAdmissionClock _clock;
  final bool _monotonic;
  final int? _minimum, _maximum;
}

/// Data-only final guard. Every participating type is final and every stored
/// list is defensively copied. Success invokes no extension callback, iterator,
/// equality override, notifier or exception factory. More guards only conjoin
/// immutable bounds/epochs; none can invalidate an earlier predicate.
final class CommitAdmissionGuard {
  CommitAdmissionGuard({
    required List<CommitAdmissionLease> leases,
    required List<CommitAdmissionRange> ranges,
    required Object invalidLease,
    required Object invalidTime,
  }) : _leases = List.unmodifiable(leases),
       _ranges = List.unmodifiable(ranges),
       _invalidLease = invalidLease,
       _invalidTime = invalidTime;
  final List<CommitAdmissionLease> _leases;
  final List<CommitAdmissionRange> _ranges;
  final Object _invalidLease, _invalidTime;

  void check() {
    for (final lease in _leases) {
      if (lease._epoch._value != lease._expected) throw _invalidLease;
    }
    for (final range in _ranges) {
      final value = range._monotonic
          ? range._clock.monotonicMilliseconds
          : range._clock.wallMilliseconds;
      if ((range._minimum != null && value < range._minimum) ||
          (range._maximum != null && value >= range._maximum)) {
        throw _invalidTime;
      }
    }
  }
}

class _CommitAdmissionCheck {
  _CommitAdmissionCheck(this.guard);
  final CommitAdmissionGuard guard;
  bool registered = false;
}

final _receiptSupported = Expando<bool>();
final _scopeGraphs = Expando<_OwnedScopeState>();
const _ownedReceiptStatement = 'OMNIPASS_OWNED_COMMIT_RECEIPT';

/// Single-use authority for one exact DB and its owned native transaction.
final class OwnedDatabaseWrite {
  OwnedDatabaseWrite._(this._ticket);
  final _OwnedTicket _ticket;
  bool _claimed = false;
  void claim(AppDatabase database) {
    if (_claimed ||
        !identical(_ticket.database, database) ||
        !_ticket.active ||
        !identical(_ticket.state.owner, _ticket) ||
        _ticket.executor == null ||
        !_ticket.receipt.registered) {
      throw StateError('Invalid, foreign, completed or reused owned write');
    }
    _claimed = true;
  }
}

final class _OwnedReceipt {
  bool registered = false;
  bool committed = false;
}

final class _OwnedTicket {
  _OwnedTicket(this.database, this.state);
  final AppDatabase database;
  final _OwnedScopeState state;
  final receipt = _OwnedReceipt();
  _OwnedTransactionExecutor? executor;
  bool active = false;
}

final class _OwnedScopeState {
  _OwnedScopeState(this.supported);
  final bool supported;
  int scopes = 0, opens = 0, intents = 0;
  _OwnedTicket? owner;
  Completer<void>? _drainWaiter;

  bool get _idle => owner == null && scopes == 0 && opens == 0 && intents == 0;

  /// 等待 owned 层完全空闲（无 owned 顶层事务、无 scope/open/intent）。
  /// 维护 barrier 用它排空「DB 事务已 rollback、补偿尚未 settle」的窗口——
  /// 该窗口里 interceptor 层 _inFlight 已归零，但 owner 仍非 null。
  Future<void> drain() {
    if (_idle) return Future.value();
    _drainWaiter ??= Completer<void>();
    return _drainWaiter!.future;
  }

  void _settleDrain() {
    if (_idle) {
      final waiter = _drainWaiter;
      _drainWaiter = null;
      waiter?.complete();
    }
  }

  /// 释放 owned 顶层事务所有权（_runOwned finally 调用），并唤醒 drain 等待者。
  void releaseOwner() {
    owner = null;
    _settleDrain();
  }

  _OwnedTicket reserve(AppDatabase db) {
    if (!supported ||
        owner != null ||
        scopes != 0 ||
        opens != 0 ||
        intents != 0) {
      throw StateError(
        'Owned top-level transaction requires an idle supported DB',
      );
    }
    return owner = _OwnedTicket(db, this);
  }

  void check(QueryExecutor executor) {
    if (owner != null &&
        !(executor is _OwnedScopeExecutor &&
            identical(executor.ticket, owner))) {
      throw StateError('Database reserved by an owned top-level transaction');
    }
  }

  void Function() intent(QueryExecutor executor) {
    check(executor);
    intents++;
    return _once(() {
      intents--;
      _settleDrain();
    });
  }
}

void Function() _once(void Function() release) {
  var released = false;
  return () {
    if (!released) {
      released = true;
      release();
    }
  };
}

class _OwnedScopeExecutor extends QueryExecutor {
  _OwnedScopeExecutor.root(this.inner, {required bool supported})
    : state = _scopeGraphs[inner] ??= _OwnedScopeState(supported),
      ticket = null,
      release = null;
  _OwnedScopeExecutor.child(this.inner, this.state, this.ticket, this.release);
  final QueryExecutor inner;
  final _OwnedScopeState state;
  final _OwnedTicket? ticket;
  final void Function()? release;
  @override
  SqlDialect get dialect => inner.dialect;
  @override
  Future<bool> ensureOpen(QueryExecutorUser user) async {
    state.opens++;
    try {
      final opened = await inner.ensureOpen(user);
      if (!opened) release?.call();
      return opened;
    } catch (_) {
      release?.call();
      rethrow;
    } finally {
      state.opens--;
      state._settleDrain();
    }
  }

  TransactionExecutor _begin(_OwnedTicket? owned) {
    state.scopes++;
    final done = _once(() {
      state.scopes--;
      state._settleDrain();
    });
    try {
      return _OwnedTransactionExecutor(
        inner.beginTransaction(),
        state,
        owned,
        done,
      );
    } catch (_) {
      done();
      rethrow;
    }
  }

  @override
  TransactionExecutor beginTransaction() {
    state.check(this);
    return _begin(ticket);
  }

  @override
  QueryExecutor beginExclusive() {
    state.check(this);
    state.scopes++;
    final done = _once(() {
      state.scopes--;
      state._settleDrain();
    });
    try {
      return _OwnedScopeExecutor.child(
        inner.beginExclusive(),
        state,
        ticket,
        done,
      );
    } catch (_) {
      done();
      rethrow;
    }
  }

  Future<void>? _closing;
  // AppDatabase awaits this exact close; Drift's subsequent unawaited close
  // must observe the same finalization, not close the underlying child twice.
  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await inner.close();
    } finally {
      release?.call();
    }
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(String s, List<Object?> a) =>
      inner.runSelect(s, a);
  @override
  Future<int> runInsert(String s, List<Object?> a) => inner.runInsert(s, a);
  @override
  Future<int> runUpdate(String s, List<Object?> a) => inner.runUpdate(s, a);
  @override
  Future<int> runDelete(String s, List<Object?> a) => inner.runDelete(s, a);
  @override
  Future<void> runCustom(String s, [List<Object?>? a]) => inner.runCustom(s, a);
  @override
  Future<void> runBatched(BatchedStatements s) => inner.runBatched(s);
}

final class _OwnedTransactionExecutor extends _OwnedScopeExecutor
    implements TransactionExecutor {
  _OwnedTransactionExecutor(
    TransactionExecutor super.inner,
    super.state,
    super.ticket,
    super.release,
  ) : super.child();
  TransactionExecutor get tx => inner as TransactionExecutor;
  @override
  bool get supportsNestedTransactions => tx.supportsNestedTransactions;
  @override
  Future<void> send() async {
    // On COMMIT failure keep the lease until Drift has rolled back.
    await tx.send();
    if (ticket != null &&
        identical(ticket!.executor, this) &&
        !ticket!.receipt.committed) {
      throw StateError('Owned executor did not acknowledge durable COMMIT');
    }
    release?.call();
  }

  @override
  Future<void> rollback() async {
    try {
      await tx.rollback();
    } finally {
      release?.call();
    }
  }
}

final class _OwnedEntry extends _OwnedScopeExecutor {
  _OwnedEntry(_OwnedScopeExecutor root, _OwnedTicket ticket)
    : super.child(root.inner, root.state, ticket, null);
  @override
  TransactionExecutor beginTransaction() {
    final owned = ticket!;
    if (!identical(state.owner, owned) || owned.executor != null) {
      throw StateError('Owned start reused');
    }
    return owned.executor = _begin(owned) as _OwnedTransactionExecutor;
  }
}

final class _OwnedConnectionUser extends DatabaseConnectionUser {
  _OwnedConnectionUser(this.attachedDatabase, QueryExecutor executor)
    : super(executor);
  @override
  final AppDatabase attachedDatabase;
  @override
  DatabaseConnectionUser get resolvedEngine => this;
}

QueryExecutor _withCommitAdmission(QueryExecutor executor) {
  if (executor is! NativeDatabase) return executor;
  final wrapped = _admissionExecutors[executor] ??= DelegatedDatabase(
    _CommitAdmissionDelegate(executor.delegate),
    isSequential: executor.isSequential,
    logStatements: executor.logStatements,
  );
  _receiptSupported[wrapped] = true;
  _scopeGraphs[wrapped] = _scopeGraphs[executor] ??= _OwnedScopeState(true);
  return wrapped;
}

/// Keep the native leaf fenced *below* subsequently attached interceptors.
///
/// Drift's QueryExecutor interceptor is outside its transaction scheduler: a
/// check there would still precede both interceptor awaits and the executor's
/// own queue. This more-specific NativeDatabase extension preserves the normal
/// interceptor API while installing the same leaf adapter as AppDatabase's
/// production opener and plain test constructor. It does not skip interceptors.
/// Callers holding a QueryExecutor must install the leaf before wrapping it;
/// registration on an unfenced backend fails closed, before business writes.
extension NativeCommitAdmission on NativeDatabase {
  QueryExecutor interceptWith(QueryInterceptor interceptor) {
    final base = _withCommitAdmission(this);
    final wrapped = ApplyInterceptor(base).interceptWith(interceptor);
    _receiptSupported[wrapped] = true;
    _scopeGraphs[wrapped] = _scopeGraphs[base];
    return wrapped;
  }
}

/// Runs after Drift has acquired its statement lock. NativeDatabase's delegate
/// executes runCustom synchronously up to the actual SQLite call: there is no
/// await or scheduler between these checks and dispatch of COMMIT / RELEASE.
/// No schema, SQLite hook, authorization flag or post-commit compensation is used.
class _CommitAdmissionDelegate extends DatabaseDelegate {
  _CommitAdmissionDelegate(this.inner);
  final DatabaseDelegate inner;
  final List<List<CommitAdmissionGuard>> _frames = [];
  _OwnedReceipt? _ownedReceipt;
  NoTransactionDelegate get _transactions =>
      inner.transactionDelegate as NoTransactionDelegate;

  @override
  bool get isInTransaction => inner.isInTransaction;
  @override
  set isInTransaction(bool value) => inner.isInTransaction = value;
  @override
  DbVersionDelegate get versionDelegate => inner.versionDelegate;
  @override
  TransactionDelegate get transactionDelegate => inner.transactionDelegate;
  @override
  FutureOr<bool> get isOpen => inner.isOpen;
  @override
  Future<void> open(QueryExecutorUser db) => inner.open(db);
  @override
  void notifyDatabaseOpened(OpeningDetails details) =>
      inner.notifyDatabaseOpened(details);
  @override
  Future<void> close() async {
    try {
      await inner.close();
    } finally {
      _frames.clear();
      _ownedReceipt = null;
    }
  }

  @override
  Future<QueryResult> runSelect(String statement, List<Object?> args) =>
      inner.runSelect(statement, args);
  @override
  Future<int> runUpdate(String statement, List<Object?> args) =>
      inner.runUpdate(statement, args);
  @override
  Future<int> runInsert(String statement, List<Object?> args) =>
      inner.runInsert(statement, args);
  @override
  Future<void> runBatched(BatchedStatements statements) =>
      inner.runBatched(statements);

  @override
  Future<void> runCustom(String statement, List<Object?> args) async {
    if (statement == _ownedReceiptStatement) {
      if (_frames.length != 1 ||
          args.length != 1 ||
          args.single is! _OwnedReceipt ||
          _ownedReceipt != null) {
        throw StateError('Owned receipt requires one real top-level frame');
      }
      _ownedReceipt = args.single as _OwnedReceipt;
      _ownedReceipt!.registered = true;
      return;
    }
    if (statement == _commitAdmissionStatement) {
      if (_frames.isEmpty ||
          args.length != 1 ||
          args.single is! _CommitAdmissionCheck) {
        throw StateError(
          'COMMIT admission requires an active fenced transaction',
        );
      }
      final request = args.single as _CommitAdmissionCheck;
      _frames.last.add(request.guard);
      request.registered = true;
      return;
    }

    final transactions = _transactions;
    if (statement == transactions.commit) {
      // Synchronous, after *all* outer interceptor and scheduler awaits.
      for (final frame in _frames) {
        for (final check in frame) {
          check.check();
        }
      }
      await inner.runCustom(statement, args);
      _ownedReceipt?.committed = true;
      _ownedReceipt = null;
      _frames.clear();
    } else if (statement == transactions.rollback) {
      try {
        await inner.runCustom(statement, args);
      } finally {
        _frames.clear();
        _ownedReceipt = null;
      }
    } else if (statement == transactions.start) {
      await inner.runCustom(statement, args);
      _frames.add([]);
    } else if (_frames.isNotEmpty &&
        statement == transactions.savepoint(_frames.length)) {
      await inner.runCustom(statement, args);
      _frames.add([]);
    } else if (_frames.length > 1 &&
        statement == transactions.release(_frames.length - 1)) {
      final checks = _frames.last;
      for (final check in checks) {
        check.check();
      }
      await inner.runCustom(statement, args);
      _frames.removeLast();
      // RELEASE is not durable. Carry successful inner fences to outer COMMIT.
      _frames.last.addAll(checks);
    } else if (_frames.length > 1 &&
        statement == transactions.rollbackToSavepoint(_frames.length - 1)) {
      try {
        await inner.runCustom(statement, args);
      } finally {
        _frames.removeLast();
      }
    } else {
      await inner.runCustom(statement, args);
    }
  }
}
