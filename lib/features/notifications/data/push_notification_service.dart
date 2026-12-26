import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class PushNotificationService {
  PushNotificationService._();

  static StreamSubscription<String>? _tokenRefreshSubscription;
  static SupabaseClient? _client;
  static String? _registeredUserId;
  static String? _registeredToken;
  static bool _initialized = false;

  static Future<void> initialize() async {
    if (_initialized) return;
    await FirebaseMessaging.instance.setAutoInitEnabled(true);
    _tokenRefreshSubscription =
        FirebaseMessaging.instance.onTokenRefresh.listen((token) {
      _registeredToken = token;
      _saveToken(token).catchError((_) {});
    });
    _initialized = true;
  }

  static Future<void> registerCurrentDevice(SupabaseClient client) async {
    final user = client.auth.currentUser;
    if (user == null) return;
    if (!_initialized) await initialize();

    _client = client;
    _registeredUserId = user.id;

    final settings = await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    if (settings.authorizationStatus == AuthorizationStatus.denied) return;

    // FCM HTTP v1 requires the registration token, not a Firebase Installation ID.
    final token = await FirebaseMessaging.instance.getToken();
    if (token == null || token.isEmpty) return;
    _registeredToken = token;
    await _saveToken(token);
  }

  static Future<void> _saveToken(String token) async {
    final client = _client;
    final userId = _registeredUserId;
    if (client == null || userId == null || token.isEmpty) return;
    await client.from('user_push_tokens').upsert({
      'token': token,
      'user_id': userId,
      'platform': 'android',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'token');
  }

  static Future<void> unregisterCurrentDevice(SupabaseClient client) async {
    final userId = client.auth.currentUser?.id;
    if (userId == null) return;
    final token = _registeredToken;
    if (token != null) {
      await client.from('user_push_tokens')
          .delete()
          .eq('user_id', userId)
          .eq('token', token);
    }
    if (_registeredUserId == userId) {
      _registeredToken = null;
      _registeredUserId = null;
      _client = null;
    }
  }

  static Future<void> dispose() async {
    await _tokenRefreshSubscription?.cancel();
    _tokenRefreshSubscription = null;
    _registeredToken = null;
    _registeredUserId = null;
    _client = null;
    _initialized = false;
  }
}
