import 'package:flutter/material.dart';

import '../../../services/pairing_service.dart';

/// Suspension screen only: no database, camera, network or secret access.
class DeviceScanPage extends StatelessWidget {
  const DeviceScanPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('扫一扫')),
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
        ],
      ),
    );
  }
}
