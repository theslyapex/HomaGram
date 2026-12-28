import 'app_language.dart';
import '../l10n/generated/app_localizations.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'dart:math' as math;

import 'package:app_links/app_links.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../features/auth/data/auth_service.dart';
import '../features/auth/data/multi_account_service.dart';
import '../features/auth/presentation/auth_gate.dart';
import '../features/bootstrap/presentation/bootstrap_screen.dart';
import '../features/home/presentation/shared_post_screen.dart';
import '../features/messaging/data/messaging_service.dart';
import '../features/messaging/presentation/chat_screen.dart';
import '../features/notifications/data/push_notification_service.dart';
import '../features/notifications/presentation/notifications_screen.dart';
import '../features/support/data/support_service.dart';
import '../features/support/presentation/support_chat_screen.dart';
import 'bug_report_service.dart';
import 'theme/app_theme.dart';
import 'presentation/homagram_branding.dart';

final GlobalKey<NavigatorState> homagramNavigatorKey = GlobalKey<NavigatorState>();

class HomaGramApp extends StatefulWidget {
  const HomaGramApp({required this.supabaseConfigured, super.key});

  final bool supabaseConfigured;

  @override
  State<HomaGramApp> createState() => _HomaGramAppState();
}

class _HomaGramAppState extends State<HomaGramApp> with WidgetsBindingObserver {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSubscription;
  StreamSubscription<dynamic>? _authSubscription;
  StreamSubscription<RemoteMessage>? _pushOpenSubscription;
  StreamSubscription<RemoteMessage>? _foregroundPushSubscription;
  StreamSubscription<AccelerometerEvent>? _shakeSubscription;
  Timer? _presenceHeartbeat;
  DateTime _lastShakeAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _bugReportDialogOpen = false;
  bool? _lastPresenceState;
  String? _lastPresenceUserId;
  String? _activitySessionId;
  String? _activityUserId;
  bool _activitySessionEnded = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_checkForOptionalUpdate());
    });
    if (!widget.supabaseConfigured) return;
    BugReportPreferences.load();
    _shakeSubscription = accelerometerEventStream().listen(
      _handleAccelerometer,
      onError: (_) {},
    );

    _authSubscription = AuthService.client.auth.onAuthStateChange.listen((_) {
      _syncPresence();
      _syncPushRegistration();
      _syncTheme();
    });
    _syncPresence();
    _syncPushRegistration();
    _syncTheme();
    PushNotificationService.setNotificationTapHandler((_) {
      if (AuthService.client.auth.currentSession != null) {
        _openNotificationsInbox();
      }
    });
    _linkSubscription = _appLinks.uriLinkStream.listen(_handleUri);
    _appLinks.getInitialLink().then(_handleUri).catchError((_) {});

    try {
      _pushOpenSubscription =
          FirebaseMessaging.onMessageOpenedApp.listen(_handlePushOpen);
      _foregroundPushSubscription =
          FirebaseMessaging.onMessage.listen(_showForegroundPush);
      FirebaseMessaging.instance
          .getInitialMessage()
          .then(_handlePushOpen)
          .catchError((_) {});
    } catch (error) {
      debugPrint('Push-open routing unavailable: $error');
    }
  }

  static const String _updateManifestUrl =
      'https://raw.githubusercontent.com/theslyapex/HomaGram/main/app_update.json';
  int _compareVersions(String current, String latest) {
    List<int> parts(String value) => value
        .trim()
        .replaceFirst(RegExp(r'^v', caseSensitive: false), '')
        .split('.')
        .map((part) => int.tryParse(part.replaceAll(RegExp(r'[^0-9].*
    if (!BugReportPreferences.shakeEnabled.value ||
        AuthService.client.auth.currentUser == null) return;
    final magnitude = math.sqrt(
      event.x * event.x + event.y * event.y + event.z * event.z,
    );
    if (magnitude < 22) return;
    final now = DateTime.now();
    if (now.difference(_lastShakeAt) < const Duration(seconds: 3)) return;
    _lastShakeAt = now;
    unawaited(_openQuickBugReport());
  }

  Future<void> _openQuickBugReport() async {
    if (_bugReportDialogOpen || !mounted) return;
    _bugReportDialogOpen = true;
    final controller = TextEditingController();
    try {
      final bytes = await BugReportPreferences.captureScreen();
      final dialogContext = homagramNavigatorKey.currentContext;
      if (!mounted || dialogContext == null || bytes == null) return;
      final t = AppLocalizations.of(dialogContext)!;
      final send = await showDialog<bool>(
        context: dialogContext,
        builder: (ctx) => AlertDialog(
          title: Text(t.quickBugReportTitle),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(t.quickBugReportScreenshotPrivacy,
                  style: TextStyle(fontSize: 12, height: 1.7)),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(13),
                  child: Image.memory(bytes, height: 190, fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => Text(t.quickBugReportPreviewUnavailable)),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: 1200,
                  decoration: InputDecoration(
                    labelText: t.quickBugReportDescriptionLabel,
                    hintText: t.quickBugReportDescriptionHint,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            )),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t.cancel)),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.send_rounded),
              label: Text(t.quickBugReportSend),
            ),
          ],
        ),
      );
      if (send != true || !mounted) return;
      final conversationId = await SupportService.getOrCreateConversation();
      await SupportService.sendAttachment(
        conversationId: conversationId,
        bytes: bytes,
        fileName: 'homagram-bug-report.png',
        mimeType: 'image/png',
        caption: controller.text.trim().isEmpty
            ? t.quickBugReportCaptionDefault
            : t.quickBugReportCaptionDetails(controller.text.trim()),
      );
      if (!mounted) return;
      homagramNavigatorKey.currentState?.push(MaterialPageRoute<void>(
        builder: (_) => SupportChatScreen(conversationId: conversationId),
      ));
    } catch (_) {
      final context = homagramNavigatorKey.currentContext;
      final t = context == null ? null : AppLocalizations.of(context);
      if (context != null && t != null && mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(t.quickBugReportSubmitFailed)),
      );
    } finally {
      controller.dispose();
      _bugReportDialogOpen = false;
    }
  }

  Future<void> _syncTheme() async {
    final user = AuthService.client.auth.currentUser;
    if (user == null) {
      HomaGramTheme.mode.value = ThemeMode.system;
      return;
    }
    try {
      final row = await AuthService.client.from('account_settings')
          .select('theme').eq('user_id', user.id).maybeSingle();
      if (!mounted) return;
      final theme = row?['theme'] as String? ?? 'system';
      HomaGramTheme.mode.value = switch (theme) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } catch (_) {}
  }

  void _syncPushRegistration() {
    if (!widget.supabaseConfigured ||
        AuthService.client.auth.currentUser == null) {
      return;
    }
    PushNotificationService.registerCurrentDevice(AuthService.client)
        .catchError((error) {
      debugPrint('Push token registration failed: $error');
    });
  }

  void _syncPresence() {
    final user = AuthService.client.auth.currentUser;
    if (user == null) {
      _presenceHeartbeat?.cancel();
      _presenceHeartbeat = null;
      _lastPresenceState = null;
      _lastPresenceUserId = null;
      _activityUserId = null;
      _activitySessionId = null;
      _activitySessionEnded = true;
      return;
    }
    _setPresence(AuthService.client.auth.currentSession != null);
  }

  void _setPresence(bool online) {
    final user = AuthService.client.auth.currentUser;
    if (!widget.supabaseConfigured || user == null) return;
    if (_lastPresenceUserId != user.id) {
      _lastPresenceUserId = user.id;
      _lastPresenceState = null;
    }
    if (_activityUserId != user.id) {
      _activityUserId = user.id;
      _activitySessionId = _newActivitySessionId();
      _activitySessionEnded = true;
    }
    if (_lastPresenceState == online) return;
    _lastPresenceState = online;
    _presenceHeartbeat?.cancel();
    MessagingService.updatePresence(online).catchError((_) {});
    _trackActivity(online);
    if (online) {
      _presenceHeartbeat = Timer.periodic(const Duration(seconds: 60), (_) {
        MessagingService.updatePresence(true).catchError((_) {});
        _trackActivity(true);
      });
    }
  }

  String _newActivitySessionId() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  void _trackActivity(bool active) {
    if (!widget.supabaseConfigured || AuthService.client.auth.currentUser == null) return;
    if (active && _activitySessionEnded) {
      _activitySessionId = _newActivitySessionId();
      _activitySessionEnded = false;
    }
    final id = _activitySessionId;
    if (id == null) return;
    AuthService.client.rpc('track_user_activity', params: {
      'p_session_id': id,
      'p_is_active': active,
    }).catchError((error) {
      debugPrint('Activity tracking unavailable: $error');
    });
    if (!active) _activitySessionEnded = true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _setPresence(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      _syncPushRegistration();
    }
  }

  void _showForegroundPush(RemoteMessage message) {
    if (AuthService.client.auth.currentSession == null) return;
    PushNotificationService.showForeground(message).catchError((error) {
      debugPrint('Foreground notification display failed: $error');
    });
  }

  void _openNotificationsInbox() {
    homagramNavigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => const NotificationsScreen(),
      ),
    );
  }

  void _handlePushOpen(RemoteMessage? message) {
    if (message == null ||
        AuthService.client.auth.currentSession == null) {
      return;
    }

    final data = message.data;
    final type = data['type']?.toString() ?? '';
    final id = data['entity_id']?.toString() ?? '';

    if (type == 'support_message' || type == 'support_reply') {
      if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) return;
      final isAdmin = SupportService.isSupportAdmin;
      if (type == 'support_message' && !isAdmin) return;
      if (type == 'support_reply' && isAdmin) return;

      homagramNavigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => SupportChatScreen(
            conversationId: id,
            title: isAdmin ? _t.supportRequestTitle : _t.supportChatTitle,
            isAdmin: isAdmin,
          ),
        ),
      );
      return;
    }

    const inboxTypes = {
      'follow',
      'post_like',
      'post_comment',
      'comment_reply',
      'post_repost',
      'story_reaction',
      'message_new',
      'official_announcement',
    };
    if (inboxTypes.contains(type)) _openNotificationsInbox();
  }


  void _handleUri(Uri? uri) {
    if (uri == null || uri.scheme != 'homagram') return;
    if (AuthService.client.auth.currentSession == null) return;

    if (uri.host == 'post') {
      final id = uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
      if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) return;
      homagramNavigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => SharedPostScreen(postId: id),
        ),
      );
      return;
    }

    if (uri.host == 'group') {
      final token = uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(token)) return;
      unawaited(_openGroupInvite(token));
    }
  }

  Future<void> _openGroupInvite(String token) async {
    try {
      final conversationId = await MessagingService.joinGroupByInvite(token);
      final row = await AuthService.client
          .from('conversations')
          .select('title')
          .eq('id', conversationId)
          .single();
      final title = row['title'] as String? ?? _t.group;
      final navigator = homagramNavigatorKey.currentState;
      if (navigator == null) return;
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            conversationId: conversationId,
            title: title,
          ),
        ),
      );
    } catch (error) {
      debugPrint('Group invite deep link failed: $error');
      final context = homagramNavigatorKey.currentContext;
      if (context != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_t.groupInviteInvalid),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    unawaited(MultiAccountService.dispose());
    WidgetsBinding.instance.removeObserver(this);
    _linkSubscription?.cancel();
    _authSubscription?.cancel();
    _pushOpenSubscription?.cancel();
    _foregroundPushSubscription?.cancel();
    _shakeSubscription?.cancel();
    _presenceHeartbeat?.cancel();
    if (widget.supabaseConfigured &&
        AuthService.client.auth.currentUser != null) {
      MessagingService.updatePresence(false).catchError((_) {});
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: HomaGramTheme.mode,
      builder: (context, themeMode, _) {
        return AnimatedBuilder(
          animation: AppLanguage.instance,
          builder: (context, __) {
            return RepaintBoundary(
              key: homagramScreenCaptureKey,
              child: MaterialApp(
                navigatorKey: homagramNavigatorKey,
                title: 'HomaGram',
                debugShowCheckedModeBanner: false,
                locale: AppLanguage.instance.locale,
                supportedLocales: const [
                  Locale('fa'),
                  Locale('en'),
                  Locale('ar'),
                ],
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                theme: HomaGramTheme.light,
                darkTheme: HomaGramTheme.dark,
                themeMode: themeMode,
                home: HomaGramLaunchScreen(
                  child: widget.supabaseConfigured
                      ? const AuthGate()
                      : const BootstrapScreen(supabaseConfigured: false),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
), '')) ?? 0)
        .toList();
    final a = parts(current);
    final b = parts(latest);
    final length = math.max(a.length, b.length);
    for (var i = 0; i < length; i++) {
      final left = i < a.length ? a[i] : 0;
      final right = i < b.length ? b[i] : 0;
      if (left != right) return left.compareTo(right);
    }
    return 0;
  }

  Future<void> _checkForOptionalUpdate() async {
    HttpClient? client;
    try {
      final info = await PackageInfo.fromPlatform();
      client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      final request = await client
          .getUrl(Uri.parse(_updateManifestUrl))
          .timeout(const Duration(seconds: 6));
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final response = await request.close().timeout(const Duration(seconds: 6));
      if (response.statusCode != HttpStatus.ok) return;
      final raw = await response.transform(utf8.decoder).join()
          .timeout(const Duration(seconds: 6));
      final manifest = jsonDecode(raw);
      if (manifest is! Map<String, dynamic>) return;
      final latestVersion = manifest['latest_version']?.toString() ?? '';
      final releasePage = manifest['release_page']?.toString() ??
          'https://alishams.ir/case-studies/homagram.html';
      if (latestVersion.isEmpty ||
          _compareVersions(info.version, latestVersion) >= 0 ||
          !mounted) return;
      final context = homagramNavigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => AlertDialog(
          title: const Text('نسخه جدید هماگرام منتشر شده است'),
          content: Text(
            'نسخه فعلی شما ${info.version} است و نسخه جدید ${latestVersion} در دسترس قرار گرفته است.\\n\\n'
            'می‌توانید نسخه جدید را از وب‌سایت رسمی استودیو دریافت کنید. '
            'انتشار نسخه جدید در بازار ممکن است چند روز زمان ببرد؛ تا آن زمان می‌توانید با همین نسخه به استفاده از هماگرام ادامه دهید.',
            textDirection: TextDirection.rtl,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('با همین نسخه ادامه می‌دهم'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.of(dialogContext).pop();
                try {
                  await launchUrl(
                    Uri.parse(releasePage),
                    mode: LaunchMode.externalApplication,
                  );
                } catch (_) {
                  // The app remains usable if opening the page is unavailable.
                }
              },
              child: const Text('دریافت نسخه جدید'),
            ),
          ],
        ),
      );
    } catch (error) {
      debugPrint('Optional update check skipped: $error');
    } finally {
      client?.close(force: true);
    }
  }

  void _handleAccelerometer(AccelerometerEvent event) {
    if (!BugReportPreferences.shakeEnabled.value ||
        AuthService.client.auth.currentUser == null) return;
    final magnitude = math.sqrt(
      event.x * event.x + event.y * event.y + event.z * event.z,
    );
    if (magnitude < 22) return;
    final now = DateTime.now();
    if (now.difference(_lastShakeAt) < const Duration(seconds: 3)) return;
    _lastShakeAt = now;
    unawaited(_openQuickBugReport());
  }

  Future<void> _openQuickBugReport() async {
    if (_bugReportDialogOpen || !mounted) return;
    _bugReportDialogOpen = true;
    final controller = TextEditingController();
    try {
      final bytes = await BugReportPreferences.captureScreen();
      final dialogContext = homagramNavigatorKey.currentContext;
      if (!mounted || dialogContext == null || bytes == null) return;
      final t = AppLocalizations.of(dialogContext)!;
      final send = await showDialog<bool>(
        context: dialogContext,
        builder: (ctx) => AlertDialog(
          title: Text(t.quickBugReportTitle),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(t.quickBugReportScreenshotPrivacy,
                  style: TextStyle(fontSize: 12, height: 1.7)),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(13),
                  child: Image.memory(bytes, height: 190, fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => Text(t.quickBugReportPreviewUnavailable)),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: 1200,
                  decoration: InputDecoration(
                    labelText: t.quickBugReportDescriptionLabel,
                    hintText: t.quickBugReportDescriptionHint,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            )),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t.cancel)),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.send_rounded),
              label: Text(t.quickBugReportSend),
            ),
          ],
        ),
      );
      if (send != true || !mounted) return;
      final conversationId = await SupportService.getOrCreateConversation();
      await SupportService.sendAttachment(
        conversationId: conversationId,
        bytes: bytes,
        fileName: 'homagram-bug-report.png',
        mimeType: 'image/png',
        caption: controller.text.trim().isEmpty
            ? t.quickBugReportCaptionDefault
            : t.quickBugReportCaptionDetails(controller.text.trim()),
      );
      if (!mounted) return;
      homagramNavigatorKey.currentState?.push(MaterialPageRoute<void>(
        builder: (_) => SupportChatScreen(conversationId: conversationId),
      ));
    } catch (_) {
      final context = homagramNavigatorKey.currentContext;
      final t = context == null ? null : AppLocalizations.of(context);
      if (context != null && t != null && mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(t.quickBugReportSubmitFailed)),
      );
    } finally {
      controller.dispose();
      _bugReportDialogOpen = false;
    }
  }

  Future<void> _syncTheme() async {
    final user = AuthService.client.auth.currentUser;
    if (user == null) {
      HomaGramTheme.mode.value = ThemeMode.system;
      return;
    }
    try {
      final row = await AuthService.client.from('account_settings')
          .select('theme').eq('user_id', user.id).maybeSingle();
      if (!mounted) return;
      final theme = row?['theme'] as String? ?? 'system';
      HomaGramTheme.mode.value = switch (theme) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } catch (_) {}
  }

  void _syncPushRegistration() {
    if (!widget.supabaseConfigured ||
        AuthService.client.auth.currentUser == null) {
      return;
    }
    PushNotificationService.registerCurrentDevice(AuthService.client)
        .catchError((error) {
      debugPrint('Push token registration failed: $error');
    });
  }

  void _syncPresence() {
    final user = AuthService.client.auth.currentUser;
    if (user == null) {
      _presenceHeartbeat?.cancel();
      _presenceHeartbeat = null;
      _lastPresenceState = null;
      _lastPresenceUserId = null;
      _activityUserId = null;
      _activitySessionId = null;
      _activitySessionEnded = true;
      return;
    }
    _setPresence(AuthService.client.auth.currentSession != null);
  }

  void _setPresence(bool online) {
    final user = AuthService.client.auth.currentUser;
    if (!widget.supabaseConfigured || user == null) return;
    if (_lastPresenceUserId != user.id) {
      _lastPresenceUserId = user.id;
      _lastPresenceState = null;
    }
    if (_activityUserId != user.id) {
      _activityUserId = user.id;
      _activitySessionId = _newActivitySessionId();
      _activitySessionEnded = true;
    }
    if (_lastPresenceState == online) return;
    _lastPresenceState = online;
    _presenceHeartbeat?.cancel();
    MessagingService.updatePresence(online).catchError((_) {});
    _trackActivity(online);
    if (online) {
      _presenceHeartbeat = Timer.periodic(const Duration(seconds: 60), (_) {
        MessagingService.updatePresence(true).catchError((_) {});
        _trackActivity(true);
      });
    }
  }

  String _newActivitySessionId() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  void _trackActivity(bool active) {
    if (!widget.supabaseConfigured || AuthService.client.auth.currentUser == null) return;
    if (active && _activitySessionEnded) {
      _activitySessionId = _newActivitySessionId();
      _activitySessionEnded = false;
    }
    final id = _activitySessionId;
    if (id == null) return;
    AuthService.client.rpc('track_user_activity', params: {
      'p_session_id': id,
      'p_is_active': active,
    }).catchError((error) {
      debugPrint('Activity tracking unavailable: $error');
    });
    if (!active) _activitySessionEnded = true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _setPresence(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      _syncPushRegistration();
    }
  }

  void _showForegroundPush(RemoteMessage message) {
    if (AuthService.client.auth.currentSession == null) return;
    PushNotificationService.showForeground(message).catchError((error) {
      debugPrint('Foreground notification display failed: $error');
    });
  }

  void _openNotificationsInbox() {
    homagramNavigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => const NotificationsScreen(),
      ),
    );
  }

  void _handlePushOpen(RemoteMessage? message) {
    if (message == null ||
        AuthService.client.auth.currentSession == null) {
      return;
    }

    final data = message.data;
    final type = data['type']?.toString() ?? '';
    final id = data['entity_id']?.toString() ?? '';

    if (type == 'support_message' || type == 'support_reply') {
      if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) return;
      final isAdmin = SupportService.isSupportAdmin;
      if (type == 'support_message' && !isAdmin) return;
      if (type == 'support_reply' && isAdmin) return;

      homagramNavigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => SupportChatScreen(
            conversationId: id,
            title: isAdmin ? _t.supportRequestTitle : _t.supportChatTitle,
            isAdmin: isAdmin,
          ),
        ),
      );
      return;
    }

    const inboxTypes = {
      'follow',
      'post_like',
      'post_comment',
      'comment_reply',
      'post_repost',
      'story_reaction',
      'message_new',
      'official_announcement',
    };
    if (inboxTypes.contains(type)) _openNotificationsInbox();
  }


  void _handleUri(Uri? uri) {
    if (uri == null || uri.scheme != 'homagram') return;
    if (AuthService.client.auth.currentSession == null) return;

    if (uri.host == 'post') {
      final id = uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
      if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) return;
      homagramNavigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => SharedPostScreen(postId: id),
        ),
      );
      return;
    }

    if (uri.host == 'group') {
      final token = uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(token)) return;
      unawaited(_openGroupInvite(token));
    }
  }

  Future<void> _openGroupInvite(String token) async {
    try {
      final conversationId = await MessagingService.joinGroupByInvite(token);
      final row = await AuthService.client
          .from('conversations')
          .select('title')
          .eq('id', conversationId)
          .single();
      final title = row['title'] as String? ?? _t.group;
      final navigator = homagramNavigatorKey.currentState;
      if (navigator == null) return;
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            conversationId: conversationId,
            title: title,
          ),
        ),
      );
    } catch (error) {
      debugPrint('Group invite deep link failed: $error');
      final context = homagramNavigatorKey.currentContext;
      if (context != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_t.groupInviteInvalid),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    unawaited(MultiAccountService.dispose());
    WidgetsBinding.instance.removeObserver(this);
    _linkSubscription?.cancel();
    _authSubscription?.cancel();
    _pushOpenSubscription?.cancel();
    _foregroundPushSubscription?.cancel();
    _shakeSubscription?.cancel();
    _presenceHeartbeat?.cancel();
    if (widget.supabaseConfigured &&
        AuthService.client.auth.currentUser != null) {
      MessagingService.updatePresence(false).catchError((_) {});
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: HomaGramTheme.mode,
      builder: (context, themeMode, _) {
        return AnimatedBuilder(
          animation: AppLanguage.instance,
          builder: (context, __) {
            return RepaintBoundary(
              key: homagramScreenCaptureKey,
              child: MaterialApp(
                navigatorKey: homagramNavigatorKey,
                title: 'HomaGram',
                debugShowCheckedModeBanner: false,
                locale: AppLanguage.instance.locale,
                supportedLocales: const [
                  Locale('fa'),
                  Locale('en'),
                  Locale('ar'),
                ],
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                theme: HomaGramTheme.light,
                darkTheme: HomaGramTheme.dark,
                themeMode: themeMode,
                home: HomaGramLaunchScreen(
                  child: widget.supabaseConfigured
                      ? const AuthGate()
                      : const BootstrapScreen(supabaseConfigured: false),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
