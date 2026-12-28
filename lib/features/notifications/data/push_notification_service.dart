import 'dart:async';
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class PushNotificationService {
  PushNotificationService._();

  static const String channelId = 'homagram_general';
  static const String channelName = 'اعلان‌های هماگرام';
  static const String channelDescription =
      'اعلان‌های پیام‌رسان، فعالیت‌ها و اطلاعیه‌های رسمی هماگرام';

  static final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();
  static StreamSubscription<String>? _tokenRefreshSubscription;
  static SupabaseClient? _client;
  static String? _registeredUserId;
  static String? _registeredToken;
  static Completer<void>? _registrationCompleter;
  static bool _registrationInProgress = false;
  static bool _initialized = false;
  static String? _pendingTapPayload;
  static void Function(Map<String, dynamic> data)? _notificationTapHandler;

  static void setNotificationTapHandler(
    void Function(Map<String, dynamic> data) handler,
  ) {
    _notificationTapHandler = handler;
    final pending = _pendingTapPayload;
    if (pending != null) {
      _pendingTapPayload = null;
      _dispatchPayload(pending);
    }
  }

  static Future<void> initialize() async {
    if (_initialized) return;
    await _local.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('ic_stat_homagram'),
      ),
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload;
        if (payload != null) _dispatchPayload(payload);
      },
    );
    const channel = AndroidNotificationChannel(
      channelId,
      channelName,
      description: channelDescription,
      importance: Importance.high,
      playSound: true,
      enableVibration: true,
    );
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
    final launchDetails = await _local.getNotificationAppLaunchDetails();
    if (launchDetails?.didNotificationLaunchApp == true) {
      _pendingTapPayload = launchDetails?.notificationResponse?.payload;
    }
    await FirebaseMessaging.instance.setAutoInitEnabled(true);
    _tokenRefreshSubscription =
        FirebaseMessaging.instance.onRegistered.listen((installationId) {
      _registeredToken = installationId;
      _saveToken(installationId).then((_) {
        debugPrint('FCM installation registration saved successfully.');
        final completer = _registrationCompleter;
        if (completer != null && !completer.isCompleted) completer.complete();
      }).catchError((Object error) {
        debugPrint('FCM installation registration save failed: $error');
        final completer = _registrationCompleter;
        if (completer != null && !completer.isCompleted) {
          completer.completeError(error);
        }
      });
    }, onError: (Object error) {
      debugPrint('FCM installation registration stream failed: $error');
      final completer = _registrationCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(error);
      }
    });
    _initialized = true;
  }

  static void _dispatchPayload(String payload) {
    final handler = _notificationTapHandler;
    if (handler == null) {
      _pendingTapPayload = payload;
      return;
    }
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) handler(Map<String, dynamic>.from(decoded));
    } catch (_) {
      // Ignore malformed payloads instead of interrupting app startup.
    }
  }

  static Future<void> showForeground(RemoteMessage message) async {
    if (!_initialized) await initialize();
    final title = message.notification?.title?.trim();
    final body = message.notification?.body?.trim();
    if ((title == null || title.isEmpty) && (body == null || body.isEmpty)) {
      return;
    }
    final data = Map<String, dynamic>.from(message.data);
    final identity = data['notification_id']?.toString() ??
        data['entity_id']?.toString() ??
        DateTime.now().millisecondsSinceEpoch.toString();
    final notificationId = identity.hashCode & 0x7fffffff;
    final safeTitle = title?.isNotEmpty == true ? title! : 'HomaGram';
    final safeBody = body?.isNotEmpty == true ? body! : 'اعلان جدیدی دارید';
    final androidDetails = AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      icon: 'ic_stat_homagram',
      color: const Color(0xFF3195F5),
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.social,
      visibility: NotificationVisibility.private,
      playSound: true,
      enableVibration: true,
      styleInformation: BigTextStyleInformation(
        safeBody,
        contentTitle: safeTitle,
        summaryText: 'HomaGram رسمی',
      ),
    );
    await _local.show(
      notificationId,
      safeTitle,
      safeBody,
      NotificationDetails(android: androidDetails),
      payload: jsonEncode(data),
    );
  }

  static Future<void> registerCurrentDevice(SupabaseClient client) async {
    final user = client.auth.currentUser;
    if (user == null || _registrationInProgress) return;
    if (!_initialized) await initialize();
    _client = client;
    _registeredUserId = user.id;
    _registrationInProgress = true;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      if (settings.authorizationStatus == AuthorizationStatus.denied) {
        debugPrint('Push registration skipped: notification permission denied.');
        return;
      }

      final completer = Completer<void>();
      _registrationCompleter = completer;
      await FirebaseMessaging.instance.register();
      await completer.future.timeout(const Duration(seconds: 30));
    } catch (error) {
      debugPrint('Push installation registration failed: $error');
      rethrow;
    } finally {
      _registrationCompleter = null;
      _registrationInProgress = false;
    }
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
    _notificationTapHandler = null;
  }
}
