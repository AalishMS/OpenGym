import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'gemini_coach_client.dart';

/// Whether Google's API host resolves, so the Coach can say up front that it
/// needs a connection. The web has no lookup; a failed request says it there.
Future<bool> probeCoachConnection() async {
  if (kIsWeb) return true;
  try {
    final addresses = await InternetAddress.lookup(
      Uri.parse(kGeminiBaseUrl).host,
    ).timeout(const Duration(seconds: 3));
    return addresses.isNotEmpty;
  } on SocketException {
    return false;
  } on TimeoutException {
    return false;
  }
}
