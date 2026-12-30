// A1-5 实测辅助：在一个真实进程里执行 17→18 的 DDL 序列（单事务），
// 打开后输出 MIDWAY 并挂起，等待父进程 SIGKILL，用于验证「迁移中途被强杀」。
//
// 只做 schema DDL，不碰业务数据；父进程负责断言回滚结果。
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

void main(List<String> args) {
  final path = args.single;
  final db = sqlite3.open(path);
  db.execute('BEGIN IMMEDIATE');
  db.execute(
    'ALTER TABLE transaction_ledger ADD COLUMN paid_amount_cents INTEGER NULL',
  );
  db.execute(
    'ALTER TABLE transaction_ledger ADD COLUMN paid_currency TEXT NULL',
  );
  db.execute('ALTER TABLE transaction_ledger ADD COLUMN cash_direction TEXT NULL');
  db.execute(
    'ALTER TABLE asset_subscription ADD COLUMN agreed_price_cents INTEGER NULL',
  );
  db.execute(
    'CREATE TABLE command_receipt ('
    'id INTEGER PRIMARY KEY AUTOINCREMENT, '
    'user_id TEXT NOT NULL, '
    'operation_id TEXT NOT NULL, '
    'command_type TEXT NOT NULL, '
    'payload_hash TEXT NOT NULL, '
    'result_json TEXT, '
    'created_at INTEGER NOT NULL)',
  );
  stdout.writeln('MIDWAY');
  // 事务未提交；父进程在此刻强杀，SQLite 只能靠日志回滚。
  sleep(const Duration(seconds: 30));
}
