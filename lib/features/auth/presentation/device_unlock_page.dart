import 'package:flutter/material.dart';

import '../../../services/pairing_service.dart';

/// Suspension screen only: no database, camera, network or secret access.
class DeviceUnlockPage extends StatelessWidget {
  const DeviceUnlockPage({super.key, required this.onUnlocked});

  /// Retained for route compatibility; never invoked while trust is suspended.
  final void Function(String password) onUnlocked;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('手机扫码解锁')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Icon(Icons.security, size: 48),
          const SizedBox(height: 16),
          const Text(
            PairingService.pausedMessage,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
          const Text(PairingService.pausedDetails, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('返回用密码登录'),
          ),
        ],
      ),
    );
  }
}
