// 库名是测试夹具（test/support/private_session_notifications.dart，
// `part of omnipass_session`）的稳定契约，故保留命名库并豁免该风格 lint。
// ignore_for_file: unnecessary_library_name
library omnipass_session;

import 'dart:async';

import 'package:flutter/foundation.dart'
    show visibleForTesting, ValueNotifier, ValueListenable;
import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import '../core/security/trust_signature_profile.dart';
import 'trust_lifecycle.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../database/app_database.dart';
import 'auth_service.dart';
import 'asset_service.dart';
import 'notification_service.dart';
import 'session_notification_action.dart';
import '../core/security/secure_storage_service.dart';
import '../core/security/recovery_code_service.dart';
import 'database_context.dart';

part 'session_manager_impl.dart';
part 'trust_kernel.dart';
