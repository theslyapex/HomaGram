import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import 'package:homagram/app/presentation/homagram_branding.dart';
import 'package:flutter/material.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:gal/gal.dart';
import 'package:screen_protector/screen_protector.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'voice_message_widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/messaging_service.dart';
import '../../home/presentation/shared_post_screen.dart';
import '../../home/data/reel_watch_service.dart';
import '../../home/presentation/reel_watch_party_screen.dart';
import '../../home/presentation/public_profile_screen.dart';
import '../../verification/presentation/verification_request_screen.dart';
import '../../../core/utils/persian_date.dart';
import '../../../l10n/generated/app_localizations.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    required this.conversationId,
    required this.title,
    this.initialConversationKind,
    this.initialPhotoUrl,
    this.initialIsVerified = false,
    this.initialIsSystemChannel = false,
    super.key,
  });

  final String conversationId;
  final String title;
  final String? initialConversationKind;
  final String? initialPhotoUrl;
  final bool initialIsVerified;
  final bool initialIsSystemChannel;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final _picker = ImagePicker();
  List<Map<String, dynamic>> _messages = [];
  RealtimeChannel? _channel;
  RealtimeChannel? _channelViewCountsChannel;
  RealtimeChannel? _presenceChannel;
  RealtimeChannel? _watchInviteChannel;
  RealtimeChannel? _incomingWatchChannel;
  bool _watchInvitePrompted = false;
  bool _watchSessionOpened = false;
  String _presenceLabel = '';
  bool _loading = true;
  bool _sending = false;
  bool _voiceRecording = false;
  final GlobalKey _voiceRecorderKey = GlobalKey();
  String? _error;
  String? _replyToId;
  String? _replyToBody;
  String? _peerUserId;
  String? _peerAvatarUrl;
  String? _peerDisplayName;
  String _conversationKind = 'direct';
  String? _conversationPhotoUrl;
  String _myConversationRole = 'member';
  bool _membersCanSendMessages = true;
  bool _membersCanSendMedia = true;
  bool _isVerifiedChannel = false;
  bool _isSystemChannel = false;
  int _slowModeSeconds = 0;
  bool _hasDraft = false;
  int _chatThemeIndex = 0;
  final Set<String> _selectedMessageIds = <String>{};
  final Map<String, Timer> _pendingChannelViewTimers = <String, Timer>{};
  final Set<String> _recordedChannelViews = <String>{};

  static const List<Color> _chatThemes = [
    Color(0xFF6750A4), Color(0xFF087F8C), Color(0xFF2563EB),
    Color(0xFFB45309), Color(0xFFBE185D), Color(0xFF475569),
  ];

  Color get _chatAccent => _chatThemeIndex == 0
      ? Theme.of(context).colorScheme.primary
      : _chatThemes[_chatThemeIndex];

  Future<void> _loadChatTheme() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt('homagram_chat_theme_${widget.conversationId}') ?? 0;
    if (mounted && saved >= 0 && saved < _chatThemes.length) {
      setState(() => _chatThemeIndex = saved);
    }
  }

  Future<void> _selectChatTheme() async {
    final isFa = Localizations.localeOf(context).languageCode == 'fa';
    final selected = await showModalBottomSheet<int>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(isFa ? 'تم گفتگو' : 'Chat theme', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Text(isFa ? 'رنگ حباب‌ها و عناصر گفتگو را انتخاب کن' : 'Choose the accent for bubbles and chat controls', style: Theme.of(sheetContext).textTheme.bodySmall),
          const SizedBox(height: 18),
          Wrap(spacing: 14, runSpacing: 14, children: [
            for (var i = 0; i < _chatThemes.length; i++)
              InkWell(
                borderRadius: BorderRadius.circular(30),
                onTap: () => Navigator.pop(sheetContext, i),
                child: Container(
                  width: 48, height: 48,
                  decoration: BoxDecoration(
                    color: i == 0 ? Theme.of(sheetContext).colorScheme.primary : _chatThemes[i],
                    shape: BoxShape.circle,
                    border: Border.all(color: _chatThemeIndex == i ? Theme.of(sheetContext).colorScheme.onSurface : Colors.transparent, width: 3),
                  ),
                  child: _chatThemeIndex == i ? const Icon(Icons.check_rounded, color: Colors.white) : null,
                ),
              ),
          ]),
          const SizedBox(height: 18),
          Container(
            width: double.infinity, padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: (_chatThemeIndex == 0 ? Theme.of(sheetContext).colorScheme.primary : _chatThemes[_chatThemeIndex]).withValues(alpha: .13), borderRadius: BorderRadius.circular(16)),
            child: Text(isFa ? 'پیش‌نمایش ظاهر پیام‌ها' : 'Message appearance preview', style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
      ),
    );
    if (selected == null || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('homagram_chat_theme_${widget.conversationId}', selected);
    if (mounted) setState(() => _chatThemeIndex = selected);
  }

  void _onComposerChanged() {
    final hasDraft = _controller.text.trim().isNotEmpty;
    if (mounted && hasDraft != _hasDraft) {
      setState(() => _hasDraft = hasDraft);
    }
  }

  bool get _canSendText => _conversationKind != 'group' ||
      _myConversationRole != 'member' || _membersCanSendMessages;
  bool get _canSendMedia => _conversationKind != 'group' ||
      _myConversationRole != 'member' || _membersCanSendMedia;

  String get _myId => Supabase.instance.client.auth.currentUser!.id;

  String _messageSendError(Object error, String fallback) {
    final match = RegExp(r'SLOW_MODE_ACTIVE:(\d+)').firstMatch(error.toString());
    if (match != null) {
      final seconds = int.tryParse(match.group(1) ?? '');
      if (seconds != null) return _t.slowModeWaitMessage(seconds);
    }
    return fallback;
  }

  bool _canSendUnderSlowMode() {
    if (_conversationKind != 'group' || _myConversationRole != 'member' ||
        _slowModeSeconds <= 0) return true;
    DateTime? lastOwnMessage;
    for (final message in _messages.reversed) {
      if (message['sender_id'] == _myId) {
        lastOwnMessage = DateTime.tryParse(message['created_at'] as String? ?? '')?.toLocal();
        if (lastOwnMessage != null) break;
      }
    }
    if (lastOwnMessage == null) return true;
    final remaining = _slowModeSeconds -
        DateTime.now().difference(lastOwnMessage).inSeconds;
    if (remaining <= 0) return true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_t.slowModeWaitMessage(remaining))),
    );
    return false;
  }

  @override
  void initState() {
    super.initState();
    _conversationKind = widget.initialConversationKind ?? 'direct';
    _conversationPhotoUrl = widget.initialPhotoUrl;
    _isVerifiedChannel = widget.initialIsVerified;
    _isSystemChannel = widget.initialIsSystemChannel;
    if (_conversationKind == 'channel') _presenceLabel = '';
    _controller.addListener(_onComposerChanged);
    _loadChatTheme();
    _refresh();
    _loadConversationMetadata();
    _channel = MessagingService.watchConversation(widget.conversationId, _refresh);
    _presenceChannel = MessagingService.watchPresence(_refreshPresence);
    _refreshPresence();
  }

  Future<void> _loadConversationMetadata() async {
    try {
      final row = await Supabase.instance.client
          .from('conversations')
          .select('kind,photo_path,description,is_public,public_slug,members_can_send_messages,members_can_send_media,slow_mode_seconds')
          .eq('id', widget.conversationId)
          .maybeSingle();
      if (row == null) return;
      var channelFlags = <String, dynamic>{};
      if (row['kind'] == 'channel') {
        final channelRow = await Supabase.instance.client.from('channels')
            .select('is_verified,is_system_channel')
            .eq('conversation_id', widget.conversationId)
            .maybeSingle();
        if (channelRow != null) {
          channelFlags = Map<String, dynamic>.from(channelRow);
        }
      }
      final path = row['photo_path'] as String?;
      String? photoUrl;
      if (path != null && path.isNotEmpty) {
        photoUrl = await Supabase.instance.client.storage
            .from('conversation-photos').createSignedUrl(path, 3600);
      }
      var myRole = 'member';
      try {
        final membership = await Supabase.instance.client
            .from('conversation_members')
            .select('role')
            .eq('conversation_id', widget.conversationId)
            .eq('user_id', _myId)
            .isFilter('left_at', null)
            .maybeSingle();
        myRole = membership?['role'] as String? ?? 'member';
      } catch (error) {
        debugPrint('Conversation role load failed: $error');
      }
      if (!mounted) return;
      setState(() {
        _conversationKind = row['kind'] as String? ?? 'direct';
        _conversationPhotoUrl = photoUrl;
        _myConversationRole = myRole;
        _membersCanSendMessages = row['members_can_send_messages'] as bool? ?? true;
        _membersCanSendMedia = row['members_can_send_media'] as bool? ?? true;
        _isVerifiedChannel = channelFlags['is_verified'] == true;
        _isSystemChannel = channelFlags['is_system_channel'] == true;
        _slowModeSeconds = row['slow_mode_seconds'] as int? ?? 0;
      });
      if (row['kind'] == 'channel' && _channelViewCountsChannel == null) {
        _channelViewCountsChannel = MessagingService.watchChannelMessageViewCounts(
          widget.conversationId,
          _applyChannelMessageViewCountUpdate,
        );
      }
      if (row['kind'] == 'channel' && mounted) {
        setState(() => _presenceLabel = '');
      }
      if (row['kind'] == 'direct') {
        await _loadPeerIdentity();
        await _checkIncomingReelWatchInvite();
      }
    } catch (error) {
      debugPrint('Conversation metadata unavailable: $error');
    }
  }

  Future<void> _loadPeerIdentity() async {
    try {
      final profile = await MessagingService.loadDirectPeerProfile(widget.conversationId);
      if (!mounted || profile == null) return;
      final displayName = (profile['display_name'] as String?)?.trim();
      final username = (profile['username'] as String?)?.trim();
      setState(() {
        _peerUserId = profile['id'] as String?;
        _peerAvatarUrl = profile['avatar_url'] as String?;
        _peerDisplayName = displayName != null && displayName.isNotEmpty
            ? displayName
            : username == null || username.isEmpty ? null : '@$username';
      });
      final myId = Supabase.instance.client.auth.currentUser?.id;
      if (myId != null && _incomingWatchChannel == null) {
        _incomingWatchChannel = Supabase.instance.client
            .channel('incoming-watch-invites-$myId')
            .onPostgresChanges(
              event: PostgresChangeEvent.insert,
              schema: 'public',
              table: 'reel_watch_sessions',
              filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'invited_user_id',
                value: myId,
              ),
              callback: (_) {
                _watchInvitePrompted = false;
                unawaited(_checkIncomingReelWatchInvite());
              },
            )
            .subscribe();
      }
    } catch (error) {
      debugPrint('Direct peer profile load failed: $error');
    }
  }

  Future<void> _startReelWatchInvite() async {
    if (_conversationKind != 'direct' || _peerUserId == null) return;
    try {
      final active = await ReelWatchService.loadActiveSession(widget.conversationId);
      if (!mounted) return;
      if (active != null) {
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ReelWatchPartyScreen(
            sessionId: active.id,
            conversationId: widget.conversationId,
          ),
        ));
        return;
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('بررسی نشست فعال ناموفق بود: $error')),
      );
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('دعوت به تماشای دونفره'),
        content: const Text(
          'با شروع نشست، هر دو نفر می‌توانید پخش و جابه‌جایی ریلزها را کنترل کنید. '
          'هر لایکی که یکی از شما در نشست ثبت کند، برای هر دو حساب ذخیره می‌شود. '
          'تماس صوتی در این نسخه وجود ندارد. با ارسال دعوت موافقید؟',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(_t.cancel)),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('ارسال دعوت')),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    try {
      final sessionId = await ReelWatchService.createInvite(widget.conversationId);
      _watchSessionOpened = false;
      _watchInviteChannel = ReelWatchService.watchSession(
        sessionId: sessionId,
        onSnapshot: (row) {
          if (!mounted || _watchSessionOpened) return;
          if (row['status'] == 'ended' || row['status'] == 'expired') {
            _watchSessionOpened = true;
            _watchInviteChannel?.unsubscribe();
            final reason = row['end_reason']?.toString();
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(reason == 'declined'
                ? 'دعوت تماشای دونفره رد شد.'
                : 'دعوت تماشای دونفره منقضی یا پایان یافت.'),
            ));
            return;
          }
          if (row['status'] != 'active') return;
          _watchSessionOpened = true;
          _watchInviteChannel?.unsubscribe();
          Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ReelWatchPartyScreen(
              sessionId: sessionId,
              conversationId: widget.conversationId,
            ),
          ));
        },
        onEvent: (_) {},
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('دعوت ارسال شد؛ پس از پذیرش، تماشای مشترک آغاز می‌شود.')),
        );
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ارسال دعوت ناموفق بود: $error')),
      );
    }
  }

  Future<void> _checkIncomingReelWatchInvite() async {
    if (_watchInvitePrompted || _conversationKind != 'direct') return;
    _watchInvitePrompted = true;
    try {
      final invites = await ReelWatchService.loadPendingInvites();
      final uid = Supabase.instance.client.auth.currentUser?.id;
      final matches = invites.where((item) =>
        item.invitedUserId == uid &&
        item.conversationId == widget.conversationId &&
        item.status == 'pending').toList();
      if (matches.isEmpty || !mounted) return;
      final invite = matches.first;
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('دعوت به تماشای دونفره'),
          content: const Text(
            'همراه شما می‌خواهد ریلزها را هم‌زمان تماشا کنید. '
            'هر دو نفر می‌توانید ویدئو را کنترل کنید و هر لایکی که یکی ثبت کند '
            'برای هر دو حساب ذخیره می‌شود. تماس صوتی فعال نمی‌شود. '
            'با پذیرش، با ثبت لایک مشترک موافقت می‌کنید.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('رد دعوت')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('پذیرش و ورود')),
          ],
        ),
      );
      await ReelWatchService.respondToInvite(
        sessionId: invite.id,
        accept: accepted == true,
      );
      if (accepted == true && mounted) {
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ReelWatchPartyScreen(
            sessionId: invite.id,
            conversationId: widget.conversationId,
          ),
        ));
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('بررسی دعوت تماشای دونفره ناموفق بود: $error')),
      );
    }
  }

  void _openPeerProfile() {
    final userId = _peerUserId;
    if (userId == null || _conversationKind != 'direct') return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PublicProfileScreen(userId: userId),
    ));
  }

  void _applyChannelMessageViewCountUpdate(Map<String, dynamic> update) {
    if (!mounted || _conversationKind != 'channel') return;
    final messageId = update['message_id']?.toString();
    final rawCount = update['view_count'];
    if (messageId == null || rawCount is! num) return;
    final index = _messages.indexWhere((item) => item['id'] == messageId);
    if (index < 0) return;
    final nextCount = rawCount.toInt();
    final currentCount = _messages[index]['view_count'];
    if (currentCount is num && currentCount.toInt() >= nextCount) return;
    setState(() => _messages[index]['view_count'] = nextCount);
  }

  void _handleChannelMessageVisibility(String messageId, double visibleFraction) {
    if (_conversationKind != 'channel' || _selectedMessageIds.isNotEmpty) return;
    if (visibleFraction < .6) {
      _pendingChannelViewTimers.remove(messageId)?.cancel();
      return;
    }
    if (_recordedChannelViews.contains(messageId) ||
        _pendingChannelViewTimers.containsKey(messageId)) return;

    _pendingChannelViewTimers[messageId] = Timer(
      const Duration(milliseconds: 900),
      () async {
        _pendingChannelViewTimers.remove(messageId);
        if (!mounted || _conversationKind != 'channel') return;
        try {
          final count = await MessagingService.recordChannelMessageView(messageId);
          _recordedChannelViews.add(messageId);
          final index = _messages.indexWhere((item) => item['id'] == messageId);
          if (mounted && index >= 0) {
            final currentCount = _messages[index]['view_count'];
            final effectiveCount = currentCount is num && currentCount > count
                ? currentCount.toInt()
                : count;
            setState(() => _messages[index]['view_count'] = effectiveCount);
          }
        } catch (error) {
          debugPrint('Channel message view registration failed: $error');
        }
      },
    );
  }

  Future<void> _refresh() async {
    try {
      final messages = await MessagingService.loadMessages(widget.conversationId);
      await MessagingService.markConversationRead(widget.conversationId);
      if (!mounted) return;
      for (final message in messages) {
        final previousIndex = _messages.indexWhere((item) => item['id'] == message['id']);
        if (previousIndex >= 0) {
          final previousCount = _messages[previousIndex]['view_count'];
          final loadedCount = message['view_count'];
          if (previousCount is num &&
              (loadedCount is! num || previousCount > loadedCount)) {
            message['view_count'] = previousCount;
          }
        }
      }
      setState(() {
        _messages = messages;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _t.messagesLoadFailed;
      });
    }
  }




  String _documentMime(String extension) {
    switch (extension) {
      case 'pdf': return 'application/pdf';
      case 'doc': return 'application/msword';
      case 'docx': return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'xls': return 'application/vnd.ms-excel';
      case 'xlsx': return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'ppt': return 'application/vnd.ms-powerpoint';
      case 'pptx': return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      case 'csv': return 'text/csv';
      case 'txt': return 'text/plain';
      case 'zip': return 'application/zip';
      case 'mp3': return 'audio/mpeg';
      case 'm4a': return 'audio/mp4';
      case 'aac': return 'audio/aac';
      default: return 'application/octet-stream';
    }
  }

  Future<void> _searchMessages() async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_t.searchMessages),
        content: TextField(controller: controller, autofocus: true, decoration: InputDecoration(hintText: _t.minimumTwoCharacters)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.cancel)),
          FilledButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.search)),
        ],
      ),
    );
    final term = controller.text.trim();
    controller.dispose();
    if (!mounted || term.length < 2) return;
    try {
      final results = await MessagingService.searchMessages(widget.conversationId, term);
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context, isScrollControlled: true, showDragHandle: true,
        builder: (context) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .65,
            child: results.isEmpty
                ? Center(child: Text(_t.noMessagesFound))
                : ListView.separated(
                    itemCount: results.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = results[index];
                      return ListTile(
                        title: Text(item['body'] as String? ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text(_time(item['created_at'] as String?)),
                        onTap: () {
                          Navigator.pop(context);
                          final index = _messages.indexWhere((message) => message['id'] == item['id']);
                          if (index >= 0 && _scrollController.hasClients) {
                            final offset = (_messages.length - 1 - index) * 92.0;
                            _scrollController.animateTo(
                              offset.clamp(0.0, _scrollController.position.maxScrollExtent),
                              duration: const Duration(milliseconds: 350),
                              curve: Curves.easeOut,
                            );
                          }
                        },
                      );
                    },
                  ),
          ),
        ),
      );
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.messageSearchFailed)),
      );
    }
  }

  Future<String?> _requestMediaCaption({
    required String fileName,
    required String mediaKind,
  }) async {
    final controller = TextEditingController();
    final caption = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('افزودن کپشن یا توضیحات'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              const Icon(Icons.attach_file_rounded, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text(fileName, maxLines: 2, overflow: TextOverflow.ellipsis)),
            ]),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              minLines: 2,
              maxLines: 5,
              maxLength: 2000,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'توضیحات فایل را بنویسید (اختیاری)...',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, ''),
            child: const Text('بدون کپشن'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            icon: const Icon(Icons.send_rounded, size: 17),
            label: const Text('ارسال'),
          ),
        ],
      ),
    );
    controller.dispose();
    return caption;
  }

  Future<void> _pickMedia() async {
    if (!_canSendMedia || !_canSendUnderSlowMode()) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.image_outlined), title: Text(_t.chooseImage), onTap: () => Navigator.pop(context, 'image')),
          ListTile(leading: const Icon(Icons.timer_outlined), title: Text(_t.sendTimedImage), subtitle: Text(_t.viewOnceOnly), onTap: () => Navigator.pop(context, 'timed_image')),
          ListTile(leading: const Icon(Icons.video_library_outlined), title: Text(_t.chooseVideo), onTap: () => Navigator.pop(context, 'video')),
          ListTile(leading: const Icon(Icons.attach_file_rounded), title: Text(_t.chooseFile), onTap: () => Navigator.pop(context, 'file')),
        ]),
      ),
    );
    if (!mounted || choice == null || _sending) return;
    if (choice == 'file') {
      try {
        final result = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['pdf','doc','docx','xls','xlsx','ppt','pptx','txt','csv','zip','mp3','m4a','aac'],
          allowMultiple: false,
          withData: true,
        );
        if (result == null || result.files.isEmpty) return;
        final picked = result.files.single;
        final bytes = picked.bytes;
        if (bytes == null || bytes.isEmpty) throw StateError('File bytes unavailable');
        if (bytes.length > 52428800) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_t.fileSizeLimit)),
          );
          return;
        }
        final ext = (picked.extension ?? '').toLowerCase();
        final mime = _documentMime(ext);
        final caption = await _requestMediaCaption(
          fileName: picked.name,
          mediaKind: mime.startsWith('audio/') ? 'audio' : 'file',
        );
        if (!mounted || caption == null) return;
        setState(() => _sending = true);
        await MessagingService.sendMediaMessage(
          conversationId: widget.conversationId,
          bytes: bytes,
          fileName: picked.name,
          mimeType: mime,
          caption: caption,
        );
        await _refresh();
      } catch (error, stackTrace) {
        debugPrint('Chat file picker/send failed: $error');
        debugPrintStack(stackTrace: stackTrace);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_messageSendError(error, _t.fileSendFailed))),
        );
      } finally {
        if (mounted) setState(() => _sending = false);
      }
      return;
    }
    try {
      final XFile? file = (choice == 'image' || choice == 'timed_image')
          ? await _picker.pickImage(source: ImageSource.gallery, imageQuality: 88)
          : await _picker.pickVideo(source: ImageSource.gallery, maxDuration: const Duration(minutes: 5));
      if (file == null || !mounted) return;
      final bytes = await file.readAsBytes();
      if (bytes.length > 52428800) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t.mediaSizeLimit)));
        return;
      }
      final ext = file.name.toLowerCase().split('.').last;
      final mime = (choice == 'image' || choice == 'timed_image')
          ? (ext == 'png' ? 'image/png' : ext == 'webp' ? 'image/webp' :
              (ext == 'heic' ? 'image/heic' : ext == 'heif' ? 'image/heif' : 'image/jpeg'))
          : (ext == 'mov' ? 'video/quicktime' : ext == 'webm' ? 'video/webm' :
              (ext == '3gp' ? 'video/3gpp' : ext == '3g2' ? 'video/3gpp2' :
              ext == 'm4v' ? 'video/x-m4v' : 'video/mp4'));
      final caption = await _requestMediaCaption(
        fileName: file.name,
        mediaKind: choice == 'image' || choice == 'timed_image' ? 'image' : 'video',
      );
      if (!mounted || caption == null) return;
      setState(() => _sending = true);
      await MessagingService.sendMediaMessage(
        conversationId: widget.conversationId,
        bytes: bytes,
        fileName: file.name,
        mimeType: mime,
        caption: caption,
        viewOnce: choice == 'timed_image',
      );
      await _refresh();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_messageSendError(error, _t.mediaSendFailed))),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendVoice(Uint8List bytes, Duration duration) async {
    if (_sending || !_canSendMedia || !_canSendUnderSlowMode()) return;
    setState(() => _sending = true);
    try {
      await MessagingService.sendMediaMessage(
        conversationId: widget.conversationId,
        bytes: bytes,
        fileName: 'voice_${DateTime.now().millisecondsSinceEpoch}.m4a',
        mimeType: 'audio/mp4',
        durationMs: duration.inMilliseconds,
        replyToId: _replyToId,
      );
      if (mounted) setState(() { _replyToId = null; _replyToBody = null; });
      await _refresh();
    } catch (error) {
      debugPrint('HomaGram voice message send failed: $error');
      rethrow;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _send() async {
    if (_sending || !_canSendText || !_canSendUnderSlowMode() || _controller.text.trim().isEmpty) return;
    final text = _controller.text;
    _controller.clear();
    setState(() => _sending = true);
    try {
      await MessagingService.sendTextMessage(
        widget.conversationId,
        text,
        replyToId: _replyToId,
      );
      if (mounted) setState(() { _replyToId = null; _replyToBody = null; });
      await _refresh();
    } catch (error) {
      if (mounted) {
        _controller.text = text;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_messageSendError(error, _t.messageSendFailed))),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }


  Widget _messageContent(String body, ColorScheme colors) {
    const postMarker = 'HOMAGRAM_POST:';
    const profileMarker = 'HOMAGRAM_PROFILE:';
    if (body.startsWith(postMarker)) {
      final postId = body.substring(postMarker.length, postMarker.length + 36).trim();
      if (postId.length == 36 && RegExp(r'^[0-9a-fA-F-]{36}').hasMatch(postId)) {
        return InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => SharedPostScreen(postId: postId),
          )),
          child: SharedPostMessagePreview(postId: postId),
        );
      }
    }
    if (body.startsWith(profileMarker)) {
      final userId = body.substring(profileMarker.length).trim();
      if (userId.isNotEmpty && userId.length <= 64) {
        return InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => PublicProfileScreen(userId: userId),
          )),
          child: SharedProfileMessagePreview(userId: userId),
        );
      }
    }
    return Text(body, style: TextStyle(color: colors.onSurface, height: 1.6));
  }

  @override
  void dispose() {
    _controller.removeListener(_onComposerChanged);
    for (final timer in _pendingChannelViewTimers.values) {
      timer.cancel();
    }
    _pendingChannelViewTimers.clear();
    _controller.dispose();
    _scrollController.dispose();
    final channel = _channel;
    if (channel != null) MessagingService.removeChannel(channel);
    final viewCountsChannel = _channelViewCountsChannel;
    if (viewCountsChannel != null) MessagingService.removeChannel(viewCountsChannel);
    final presenceChannel = _presenceChannel;
    if (presenceChannel != null) MessagingService.removeChannel(presenceChannel);
    final watchInviteChannel = _watchInviteChannel;
    if (watchInviteChannel != null) ReelWatchService.removeChannel(watchInviteChannel);
    final incomingWatchChannel = _incomingWatchChannel;
    if (incomingWatchChannel != null) ReelWatchService.removeChannel(incomingWatchChannel);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final pinnedMessages = _messages.where((message) =>
      message['is_pinned'] == true && message['deleted_at'] == null).toList();
    return Scaffold(
      appBar: AppBar(
        leading: _selectedMessageIds.isNotEmpty
            ? IconButton(onPressed: _clearMessageSelection, icon: const Icon(Icons.close_rounded))
            : null,
        titleSpacing: 4,
        title: _selectedMessageIds.isNotEmpty
            ? Text(_selectedMessageIds.length.toString() + ' پیام انتخاب شد',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))
            : Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: _conversationKind == 'direct' ? _openPeerProfile : null,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 19,
                    backgroundColor: colors.primaryContainer,
                    backgroundImage: (_conversationKind == 'direct'
                            ? _peerAvatarUrl
                            : _conversationPhotoUrl) == null
                        ? null
                        : NetworkImage((_conversationKind == 'direct'
                            ? _peerAvatarUrl
                            : _conversationPhotoUrl)!),
                    child: (_conversationKind == 'direct'
                                ? _peerAvatarUrl
                                : _conversationPhotoUrl) == null
                        ? Icon(
                            _conversationKind == 'channel'
                                ? Icons.campaign_outlined
                                : _conversationKind == 'group'
                                    ? Icons.groups_rounded
                                    : Icons.person_rounded,
                            color: colors.onPrimaryContainer,
                            size: 20,
                          )
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          Flexible(child: Text(
                            _conversationKind == 'direct' && _peerDisplayName != null
                                ? _peerDisplayName!
                                : widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                          const SizedBox(width: 4),
                          HomaGramVerifiedBadge(userId: _peerUserId, size: 15),
                          if (_conversationKind == 'channel')
                            HomaGramChannelVerifiedBadge(isVerified: _isVerifiedChannel, size: 15),
                        ]),
                        if (_presenceLabel.isNotEmpty)
                          Text(_presenceLabel, style: TextStyle(
                            fontSize: 10,
                            color: _presenceLabel == _t.online
                                ? colors.primary : colors.onSurfaceVariant,
                          )),
                      ],
                    ),
                  ),
                  if (_conversationKind == 'direct')
                    Icon(Icons.chevron_right_rounded,
                      size: 18, color: colors.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ),
        actions: _selectedMessageIds.isNotEmpty
            ? [
                IconButton(
                  tooltip: 'فوروارد چندتایی',
                  onPressed: _messages.where((m) => _selectedMessageIds.contains(m['id']) &&
                    m['deleted_at'] == null && m['message_type'] == 'text').isEmpty
                      ? null : _bulkForwardSelected,
                  icon: const Icon(Icons.forward_rounded),
                ),
                IconButton(
                  tooltip: 'حذف گروهی',
                  onPressed: _bulkDeleteSelected,
                  icon: const Icon(Icons.delete_outline_rounded, color: Colors.red),
                ),
              ]
            : [
          if (_conversationKind == 'channel' && _myConversationRole == 'owner' && !_isVerifiedChannel)
            HomaGramSpringPress(child: IconButton(
              tooltip: 'درخواست تیک آبی کانال',
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => VerificationRequestScreen(conversationId: widget.conversationId),
              )),
              icon: const Icon(Icons.verified_outlined),
            )),
          if (_conversationKind == 'direct' && _peerUserId != null)
            HomaGramSpringPress(child: IconButton(
              tooltip: 'تماشای دونفره',
              onPressed: _startReelWatchInvite,
              icon: const Icon(Icons.people_alt_outlined),
            )),
          HomaGramSpringPress(child: IconButton(
            tooltip: _t.starredMessages,
            onPressed: _showStarredMessages,
            icon: const Icon(Icons.star_outline_rounded),
          )),
          HomaGramSpringPress(child: IconButton(
            tooltip: _t.searchMessages,
            onPressed: _searchMessages,
            icon: const Icon(Icons.search_rounded),
          )),
          HomaGramSpringPress(child: IconButton(
            tooltip: _t.conversationInfo,
            onPressed: _showConversationInfo,
            icon: const Icon(Icons.more_vert_rounded),
          )),
        ],
      ),
      body: Column(
        children: [
          if (pinnedMessages.isNotEmpty)
            Material(
              color: colors.primaryContainer.withValues(alpha: .55),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.push_pin_rounded),
                title: Text(_t.pinnedMessage, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                subtitle: Text(pinnedMessages.last['body'] as String? ?? _t.mediaMessage,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: Text('${pinnedMessages.length}', style: const TextStyle(fontSize: 11)),
                onTap: () => _showPinnedMessages(pinnedMessages),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!))
                    : _messages.isEmpty
                        ? _EmptyChat(kind: _conversationKind)
                        : ListView.builder(
                            controller: _scrollController,
                            reverse: true,
                            padding: const EdgeInsets.fromLTRB(14, 18, 14, 12),
                            itemCount: _messages.length,
                            itemBuilder: (context, index) {
                              final message = _messages[_messages.length - 1 - index];
                              final mine = message['sender_id'] == _myId;
                              final deleted = message['deleted_at'] != null;
                              return VisibilityDetector(
                                key: ValueKey('channel-message-view-$_conversationKind-${message['id']}'),
                                onVisibilityChanged: (info) => _handleChannelMessageVisibility(
                                  message['id'] as String, info.visibleFraction,
                                ),
                                child: Align(
                                alignment: mine ? Alignment.centerLeft : Alignment.centerRight,
                                child: Container(
                                  constraints: BoxConstraints(
                                    maxWidth: MediaQuery.sizeOf(context).width * .78,
                                  ),
                                  margin: const EdgeInsets.only(bottom: 9),
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: _selectedMessageIds.contains(message['id'])
                                        ? _chatAccent.withValues(alpha: .18)
                                        : mine
                                        ? Color.alphaBlend(_chatAccent.withValues(alpha: .20), colors.surfaceContainerHighest)
                                        : colors.surfaceContainerHighest,
                                    border: Border.all(
                                      width: _selectedMessageIds.contains(message['id']) ? 2 : 1,
                                      color: _selectedMessageIds.contains(message['id'])
                                          ? _chatAccent
                                          : mine
                                          ? _chatAccent.withValues(alpha: .22)
                                          : colors.outlineVariant.withValues(alpha: .35),
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(alpha: .035),
                                        blurRadius: 10,
                                        offset: const Offset(0, 3),
                                      ),
                                    ],
                                    borderRadius: BorderRadius.only(
                                      topLeft: const Radius.circular(18),
                                      topRight: const Radius.circular(18),
                                      bottomLeft: Radius.circular(mine ? 18 : 5),
                                      bottomRight: Radius.circular(mine ? 5 : 18),
                                    ),
                                  ),
                                  child: GestureDetector(
                                    onLongPress: () => _toggleMessageSelection(message),
                                    onDoubleTap: () => _messageActions(message),
                                    onTap: _selectedMessageIds.isNotEmpty
                                        ? () => _toggleMessageSelection(message)
                                        : null,
                                    onHorizontalDragEnd: (details) {
                                      final velocity = details.primaryVelocity ?? 0;
                                      if (velocity > 280 && !deleted) {
                                        setState(() {
                                          _replyToId = message['id'] as String;
                                          _replyToBody = message['body'] as String? ?? '';
                                        });
                                      }
                                    },
                                    child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      if (message['reply_to_id'] != null)
                                        Container(
                                          width: double.infinity,
                                          margin: const EdgeInsets.only(bottom: 7),
                                          padding: const EdgeInsets.all(8),
                                          decoration: BoxDecoration(
                                            color: colors.surface.withValues(alpha: .55),
                                            borderRadius: BorderRadius.circular(9),
                                            border: Border(right: BorderSide(color: _chatAccent, width: 3)),
                                          ),
                                          child: Text(
                                            _t.replyPrefix(message['reply_to_body'] as String? ?? _t.replyFallback),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant),
                                          ),
                                        ),
                                      if (!deleted && (message['attachments'] as List? ?? []).isNotEmpty)
                                        _attachmentPreview((message['attachments'] as List).first as Map<String, dynamic>),
                                      if (message['forwarded_from_display_name'] != null && !deleted)
                                        Align(alignment: Alignment.centerRight, child: Text(
                                          _t.forwardedFrom(message['forwarded_from_display_name'] as String),
                                          style: TextStyle(fontSize: 10, color: _chatAccent, fontWeight: FontWeight.w700),
                                        )),
                                      if (deleted)
                                        Text(_t.messageDeletedBy(message['deleted_by_name'] as String? ?? _t.userFallback),
                                          style: TextStyle(color: colors.onSurfaceVariant, height: 1.6))
                                      else if ((message['body'] as String? ?? '').trim().isNotEmpty &&
                                          (!((message['attachments'] as List? ?? []).any((a) => (a as Map<String, dynamic>)['mime_type']?.toString().startsWith('audio/') == true)) ||
                                           !const ['فایل صوتی', 'Audio file'].contains((message['body'] as String? ?? '').trim())))
                                        _messageContent(message['body'] as String? ?? '', colors),
                                      if (!deleted && (message['reactions'] as List? ?? []).isNotEmpty)
                                        _reactionSummary(message),
                                      if (!deleted && (message['is_starred'] == true || message['is_pinned'] == true))
                                        Row(mainAxisSize: MainAxisSize.min, children: [
                                          if (message['is_starred'] == true) const Icon(Icons.star_rounded, size: 13, color: Colors.amber),
                                          if (message['is_pinned'] == true) const Icon(Icons.push_pin_rounded, size: 13),
                                        ]),
                                      if (message['edited_at'] != null && !deleted)
                                        Text(_t.edited, style: TextStyle(fontSize: 9)),
                                      const SizedBox(height: 3),
                                      Row(mainAxisSize: MainAxisSize.min, children: [
                                        if (mine) ...[
                                          Icon(
                                            (message['read_count'] as int? ?? 0) > 0 ? Icons.done_all_rounded : Icons.done_rounded,
                                            size: 14,
                                            color: (message['read_count'] as int? ?? 0) > 0 ? _chatAccent : colors.onSurfaceVariant,
                                          ),
                                          if ((message['read_count'] as int? ?? 0) > 0 && _conversationKind != 'direct')
                                            Padding(
                                              padding: const EdgeInsets.only(left: 2),
                                              child: Text(
                                                '${message['read_count']}',
                                                style: TextStyle(fontSize: 9, color: _chatAccent, fontWeight: FontWeight.w700),
                                              ),
                                            ),
                                        ],
                                        const SizedBox(width: 4),
                                        Text(_time(message['created_at'] as String?),
                                          style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant)),
                                        const SizedBox(width: 6),
                                        Text(_messageDate(message['created_at'] as String?),
                                          style: TextStyle(fontSize: 9, color: colors.onSurfaceVariant)),
                                        if (_conversationKind == 'channel') ...[
                                          const SizedBox(width: 7),
                                          Icon(Icons.visibility_outlined, size: 13,
                                            color: colors.onSurfaceVariant),
                                          const SizedBox(width: 3),
                                          Text(
                                            '${message['view_count'] ?? 0}',
                                            style: TextStyle(fontSize: 10,
                                              color: colors.onSurfaceVariant,
                                              fontWeight: FontWeight.w700),
                                          ),
                                        ],
                                      ]),
                                    ],
                                  ),
                                  ),
                                ),
                              ),
                              );
                            },
                          ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              decoration: BoxDecoration(
                color: Theme.of(context).scaffoldBackgroundColor,
                border: Border(top: BorderSide(color: colors.outlineVariant.withValues(alpha: .5))),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_replyToId != null)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 7),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: colors.primaryContainer.withValues(alpha: .55),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(children: [
                        Expanded(child: Text(_t.replyPrefix(_replyToBody ?? _t.replyFallback), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        IconButton(onPressed: () => setState(() { _replyToId = null; _replyToBody = null; }), icon: const Icon(Icons.close, size: 18)),
                      ]),
                    ),
                  if (!_canSendText)
                    Padding(
                      padding: EdgeInsets.fromLTRB(8, 4, 8, 10),
                      child: Row(children: [
                        Icon(Icons.lock_outline_rounded, size: 17),
                        SizedBox(width: 8),
                        Expanded(child: Text(_t.adminsOnlyMessaging,
                          style: TextStyle(fontSize: 12))),
                      ]),
                    ),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest.withValues(alpha: .72),
                      borderRadius: BorderRadius.circular(30),
                      border: Border.all(
                        color: colors.outlineVariant.withValues(alpha: .55),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (!_voiceRecording)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 1),
                            child: IconButton(
                              tooltip: _canSendMedia ? _t.addMedia : _t.mediaSendingDisabled,
                              onPressed: _sending || !_canSendMedia ? null : _pickMedia,
                              style: IconButton.styleFrom(
                                backgroundColor: _chatAccent.withValues(alpha: .10),
                                foregroundColor: _chatAccent,
                                fixedSize: const Size(42, 42),
                              ),
                              icon: const Icon(Icons.add_rounded, size: 25),
                            ),
                          ),
                        if (!_voiceRecording)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 5),
                              child: TextField(
                                controller: _controller,
                                enabled: _canSendText,
                                minLines: 1,
                                maxLines: 5,
                                textInputAction: TextInputAction.newline,
                                decoration: InputDecoration(
                                  hintText: _canSendText ? _t.writeMessage : _t.messagingDisabled,
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  disabledBorder: InputBorder.none,
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                                ),
                              ),
                            ),
                          ),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 160),
                          switchInCurve: Curves.easeOutBack,
                          switchOutCurve: Curves.easeIn,
                          child: _hasDraft
                              ? Padding(
                                  key: const ValueKey('send-action'),
                                  padding: const EdgeInsets.only(left: 4, bottom: 1),
                                  child: IconButton.filled(
                                    tooltip: _t.sendTextMessages,
                                    onPressed: _sending || !_canSendText ? null : _send,
                                    style: IconButton.styleFrom(
                                      fixedSize: const Size(44, 44),
                                      backgroundColor: _chatAccent,
                                      foregroundColor: colors.onPrimary,
                                    ),
                                    icon: _sending
                                        ? const SizedBox(
                                            width: 18, height: 18,
                                            child: CircularProgressIndicator(strokeWidth: 2),
                                          )
                                        : const Icon(Icons.send_rounded),
                                  ),
                                )
                              : SizedBox(
                                  key: const ValueKey('voice-action'),
                                  width: _voiceRecording ? null : 48,
                                  child: VoiceRecorderButton(
                                    key: _voiceRecorderKey,
                                    enabled: !_sending && _canSendMedia,
                                    onRecordingChanged: (value) {
                                      if (mounted && _voiceRecording != value) {
                                        setState(() => _voiceRecording = value);
                                      }
                                    },
                                    onSend: _sendVoice,
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }





  String _formatLastSeen(DateTime timestamp) {
    final local = timestamp.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final seenDay = DateTime(local.year, local.month, local.day);
    final time = persianTime(local);

    if (Localizations.localeOf(context).languageCode != 'fa') {
      return _t.lastSeenAt(persianDateTime(local));
    }

    if (seenDay == today) return 'آخرین بازدید امروز ساعت $time';
    if (seenDay == today.subtract(const Duration(days: 1))) {
      return 'آخرین بازدید دیروز ساعت $time';
    }

    const months = [
      'فروردین', 'اردیبهشت', 'خرداد', 'تیر', 'مرداد', 'شهریور',
      'مهر', 'آبان', 'آذر', 'دی', 'بهمن', 'اسفند',
    ];
    final parts = persianDate(local).split('/');
    final year = parts[0];
    const digits = '۰۱۲۳۴۵۶۷۸۹';
    final asciiMonth = parts[1].replaceAllMapped(
      RegExp(r'[۰-۹]'),
      (match) => '${digits.indexOf(match.group(0)!)}',
    );
    final month = int.parse(asciiMonth);
    final day = parts[2].replaceFirst(RegExp(r'^۰'), '');
    final monthName = months[month - 1];
    return 'آخرین بازدید $day $monthName $year، ساعت $time';
  }

  Future<void> _refreshPresence() async {
    try {
      final info = await Supabase.instance.client.from('conversations')
          .select('kind').eq('id', widget.conversationId).single();
      final rows = await MessagingService.loadConversationPresence(widget.conversationId);
      final now = DateTime.now().toUtc();
      final online = rows.where((row) {
        final last = DateTime.tryParse(row['last_seen_at'] as String? ?? '');
        return row['is_online'] == true && last != null && now.difference(last).inMinutes < 2;
      }).length;
      String label;
      if (info['kind'] == 'channel') {
        // Channels are broadcast identities, not people with a last-seen state.
        label = '';
      } else if (info['kind'] == 'group') {
        label = online > 0 ? _t.onlinePeopleCount('$online') : _t.group;
      } else if (online > 0) {
        label = _t.online;
      } else if (rows.isNotEmpty && rows.first['last_seen_at'] != null) {
        final last = DateTime.tryParse(rows.first['last_seen_at'] as String);
        label = last == null ? _t.offline : _formatLastSeen(last);
      } else {
        label = _t.offline;
      }
      if (mounted && label != _presenceLabel) setState(() => _presenceLabel = label);
    } catch (_) {}
  }


  Future<void> _showChannelEngagementSettings(String conversationId) async {
    final isFa = Localizations.localeOf(context).languageCode == 'fa';
    Map<String, dynamic> settings;
    try {
      settings = await MessagingService.loadChannelEngagementSettings(conversationId);
    } catch (error) {
      debugPrint('Channel engagement settings load failed: $error');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(isFa ? 'بارگذاری تنظیمات کانال ناموفق بود.' : 'Could not load channel settings.'),
      ));
      return;
    }
    if (!mounted) return;
    final welcomeController = TextEditingController(text: settings['welcome_message'] as String? ?? '');
    final reactionsController = TextEditingController(
      text: (settings['allowed_reactions'] as List? ?? const ['❤️','👍','😂','😮','😢','🔥']).join(', '),
    );
    var reactionsEnabled = settings['reactions_enabled'] as bool? ?? true;
    final values = await showDialog<List<Object>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(isFa ? 'خوشامدگویی و واکنش‌ها' : 'Welcome & reactions'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Align(alignment: Alignment.centerRight, child: Text(
              isFa ? 'پیام خوشامدگویی اعضای جدید' : 'New member welcome message',
              style: const TextStyle(fontWeight: FontWeight.w700))),
            const SizedBox(height: 8),
            TextField(controller: welcomeController, minLines: 2, maxLines: 4, maxLength: 500,
              decoration: InputDecoration(
                hintText: isFa ? 'به کانال ما خوش آمدید...' : 'Welcome to our channel...',
                border: const OutlineInputBorder())),
            SwitchListTile(contentPadding: EdgeInsets.zero,
              title: Text(isFa ? 'فعال بودن واکنش‌ها' : 'Enable reactions'),
              value: reactionsEnabled,
              onChanged: (value) => setDialogState(() => reactionsEnabled = value)),
            Align(alignment: Alignment.centerRight, child: Text(
              isFa ? 'واکنش‌های مجاز (با ویرگول جدا کنید)' : 'Allowed reactions (comma-separated)',
              style: const TextStyle(fontWeight: FontWeight.w700))),
            const SizedBox(height: 8),
            TextField(controller: reactionsController, maxLines: 2,
              decoration: const InputDecoration(
                hintText: '❤️, 👍, 😂, 😮, 😢, 🔥',
                border: OutlineInputBorder())),
            const SizedBox(height: 6),
            Text(isFa ? 'بین ۱ تا ۱۲ واکنش یکتا وارد کنید.' : 'Enter 1–12 unique reactions.',
              style: Theme.of(dialogContext).textTheme.bodySmall),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.cancel)),
            FilledButton(onPressed: () {
              final reactions = reactionsController.text.split(',')
                  .map((value) => value.trim()).where((value) => value.isNotEmpty).toList();
              if (welcomeController.text.length > 500 || reactions.isEmpty ||
                  reactions.length > 12 || reactions.toSet().length != reactions.length ||
                  reactions.any((value) => value.length > 16)) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(SnackBar(
                  content: Text(isFa
                    ? 'پیام حداکثر ۵۰۰ نویسه و واکنش‌ها باید ۱ تا ۱۲ مورد یکتا باشند.'
                    : 'Use a welcome message up to 500 characters and 1–12 unique reactions.')));
                return;
              }
              Navigator.pop(dialogContext, <Object>[
                welcomeController.text, reactionsEnabled, reactions,
              ]);
            }, child: Text(_t.saveSettings)),
          ],
        ),
      ),
    );
    welcomeController.dispose();
    reactionsController.dispose();
    if (values == null) return;
    try {
      await MessagingService.updateChannelEngagementSettings(
        conversationId: conversationId,
        welcomeMessage: values[0] as String,
        reactionsEnabled: values[1] as bool,
        allowedReactions: List<String>.from(values[2] as List),
      );
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(isFa ? 'تنظیمات کانال ذخیره شد.' : 'Channel settings saved.')));
    } catch (error) {
      debugPrint('Channel engagement settings save failed: $error');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(isFa ? 'ذخیره تنظیمات کانال ناموفق بود.' : 'Could not save channel settings.')));
    }
  }

  Future<void> _showChannelStatistics(
    String conversationId, int fallbackMemberCount,
  ) async {
    final isFa = Localizations.localeOf(context).languageCode == 'fa';
    var loading = true;
    String? error;
    var memberCount = fallbackMemberCount;
    var messageCount = 0;
    DateTime? createdAt;
    DateTime? lastMessageAt;
    try {
      final client = Supabase.instance.client;
      final conversation = await client.from('conversations')
          .select('created_at').eq('id', conversationId).single();
      createdAt = DateTime.tryParse(conversation['created_at'] as String? ?? '')?.toLocal();
      final members = await client.from('conversation_members')
          .select('user_id').eq('conversation_id', conversationId)
          .isFilter('left_at', null).count(CountOption.exact);
      memberCount = members.count;
      final messages = await client.from('messages')
          .select('id').eq('conversation_id', conversationId)
          .isFilter('deleted_at', null).count(CountOption.exact);
      messageCount = messages.count;
      final latest = await client.from('messages')
          .select('created_at').eq('conversation_id', conversationId)
          .isFilter('deleted_at', null).order('created_at', ascending: false)
          .limit(1).maybeSingle();
      lastMessageAt = DateTime.tryParse(latest?['created_at'] as String? ?? '')?.toLocal();
      loading = false;
    } catch (exception) {
      debugPrint('Channel statistics load failed: $exception');
      loading = false;
      error = isFa ? 'بارگذاری آمار کانال ممکن نشد.' : 'Could not load channel statistics.';
    }
    if (!mounted) return;
    String dateLabel(DateTime? value) {
      if (value == null) return '—';
      return isFa
          ? '${persianDate(value)}، ${persianTime(value)}'
          : '${value.year}/${value.month.toString().padLeft(2, '0')}/${value.day.toString().padLeft(2, '0')} ${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
    }
    await showModalBottomSheet<void>(
      context: context, useSafeArea: true, showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
        child: loading
            ? const SizedBox(height: 220, child: Center(child: CircularProgressIndicator()))
            : error != null
                ? SizedBox(height: 180, child: Center(child: Text(error)))
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(isFa ? 'آمار کانال' : 'Channel statistics',
                        style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 6),
                      Text(isFa ? 'نمای کلی عملکرد و فعالیت کانال' : 'Overview of channel activity and performance',
                        style: Theme.of(sheetContext).textTheme.bodySmall),
                      const SizedBox(height: 18),
                      Row(children: [
                        Expanded(child: _channelStatTile(context: sheetContext,
                          icon: Icons.people_alt_outlined,
                          label: isFa ? 'اعضای فعلی' : 'Members', value: '$memberCount')),
                        const SizedBox(width: 10),
                        Expanded(child: _channelStatTile(context: sheetContext,
                          icon: Icons.forum_outlined,
                          label: isFa ? 'پیام‌های منتشرشده' : 'Published messages', value: '$messageCount')),
                      ]),
                      const SizedBox(height: 10),
                      _channelStatTile(context: sheetContext,
                        icon: Icons.calendar_month_outlined,
                        label: isFa ? 'تاریخ ایجاد کانال' : 'Channel created', value: dateLabel(createdAt)),
                      const SizedBox(height: 10),
                      _channelStatTile(context: sheetContext,
                        icon: Icons.update_rounded,
                        label: isFa ? 'آخرین فعالیت' : 'Latest activity', value: dateLabel(lastMessageAt)),
                    ],
                  ),
      ),
    );
  }

  Widget _channelStatTile({
    required BuildContext context,
    required IconData icon,
    required String label,
    required String value,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .55)),
      ),
      child: Row(children: [
        Icon(icon, color: colors.primary),
        const SizedBox(width: 11),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
            const SizedBox(height: 4),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w900),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          ],
        )),
      ]),
    );
  }

  Future<void> _showChannelAuditLogs(String conversationId) async {
    var loading = true;
    String? error;
    var logs = <Map<String, dynamic>>[];
    try {
      logs = await MessagingService.loadChannelAuditLogs(conversationId);
      loading = false;
    } catch (_) {
      loading = false;
      error = _t.activityHistoryLoadFailed;;
    }
    if (!mounted) return;

    String actionTitle(String action) {
      switch (action) {
        case 'channel_created': return _t.channelCreated;
        case 'member_added': return _t.memberAdded;
        case 'member_removed': return _t.memberRemoved;
        case 'member_role_changed': return _t.memberRoleChanged;
        case 'channel_permissions_changed': return _t.channelPermissionsChanged;
        case 'channel_details_changed': return _t.channelDetailsChanged;
        case 'ownership_transferred': return _t.ownershipTransferred;
        case 'invite_created': return _t.inviteCreated;
        case 'invite_revoked': return _t.inviteRevoked;
        default: return _t.adminActivity;
      }
    }

    String actionDetail(Map<String, dynamic> row) {
      final metadata = row['metadata'] is Map
          ? Map<String, dynamic>.from(row['metadata'] as Map)
          : <String, dynamic>{};
      final target = row['target_label'] as String?;
      switch (row['action']) {
        case 'member_added': return target == null ? _t.newMemberAddedToChannel : _t.memberAddedToChannel(target);
        case 'member_removed': return target == null ? _t.memberRemovedFromChannel : _t.namedMemberRemovedFromChannel(target);
        case 'member_role_changed':
          return '${metadata['old_role'] ?? '—'} ← ${metadata['new_role'] ?? '—'}';
        case 'ownership_transferred': return target == null ? _t.channelOwnershipTransferred : _t.newChannelOwner(target);
        case 'channel_permissions_changed':
          return _t.textAndMediaPermissions(metadata['members_can_post'] == true ? _t.active : _t.revoked, metadata['members_can_send_media'] == true ? _t.active : _t.revoked);
        case 'invite_created': return _t.inviteValidityAndLimit('${metadata['expires_at'] ?? '—'}', '${metadata['max_uses'] ?? '—'}');
        case 'invite_revoked': return _t.inviteCodeDisabledActivity;
        case 'channel_details_changed':
          return metadata['title'] is String ? _t.channelNameActivity(metadata['title'] as String) : _t.channelDetailsUpdatedActivity;
        case 'channel_created': return _t.channelCreatedActivity;
        default: return '';
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .78,
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(18, 8, 18, 14),
                child: Row(children: [
                  Icon(Icons.history_rounded),
                  SizedBox(width: 9),
                  Text(_t.channelActivityHistory,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                ]),
              ),
              const Divider(height: 1),
              Expanded(
                child: loading
                    ? const Center(child: CircularProgressIndicator())
                    : error != null
                        ? Center(child: Text(error))
                        : logs.isEmpty
                            ? Center(child: Text(_t.noAdminActivityYet))
                            : ListView.separated(
                                padding: const EdgeInsets.all(12),
                                itemCount: logs.length,
                                separatorBuilder: (_, __) => const SizedBox(height: 7),
                                itemBuilder: (ctx, index) {
                                  final row = logs[index];
                                  final date = DateTime.tryParse(row['created_at'] as String? ?? '')?.toLocal();
                                  final dateLabel = date == null
                                      ? ''
                                      : '${date.year}/${date.month.toString().padLeft(2, '0')}/${date.day.toString().padLeft(2, '0')}  ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
                                  return Card(
                                    margin: EdgeInsets.zero,
                                    child: ListTile(
                                      leading: const CircleAvatar(
                                        child: Icon(Icons.manage_history_rounded),
                                      ),
                                      title: Text(actionTitle(row['action'] as String? ?? ''),
                                        style: const TextStyle(fontWeight: FontWeight.w800)),
                                      subtitle: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(actionDetail(row)),
                                          const SizedBox(height: 4),
                                          Text('${row['actor_label'] ?? _t.systemAdmin} • $dateLabel',
                                            style: Theme.of(ctx).textTheme.bodySmall),
                                        ],
                                      ),
                                      isThreeLine: true,
                                    ),
                                  );
                                },
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _manageConversationInvites(String conversationId, {required bool isGroup}) async {
    var invites = <Map<String, dynamic>>[];
    var loading = true;
    String? loadError;

    try {
      invites = isGroup
          ? await MessagingService.loadGroupInvites(conversationId)
          : await MessagingService.loadChannelInvites(conversationId);
      loading = false;
    } catch (_) {
      loading = false;
      loadError = _t.inviteCodesLoadFailed;;
    }
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          Future<void> reload() async {
            setSheetState(() { loading = true; loadError = null; });
            try {
              final rows = isGroup
                  ? await MessagingService.loadGroupInvites(conversationId)
                  : await MessagingService.loadChannelInvites(conversationId);
              if (!sheetContext.mounted) return;
              setSheetState(() { invites = rows; loading = false; });
            } catch (_) {
              if (!sheetContext.mounted) return;
              setSheetState(() { loading = false; loadError = _t.listRefreshFailed;; });
            }
          }

          Future<void> createInvite() async {
            final expiryController = TextEditingController(text: '168');
            final usesController = TextEditingController(text: '100');
            final formKey = GlobalKey<FormState>();
            final values = await showDialog<List<int>>(
              context: sheetContext,
              builder: (dialogContext) => AlertDialog(
                title: Text(_t.createNewInviteCode),
                content: Form(
                  key: formKey,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextFormField(
                      controller: expiryController,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: _t.validityHours),
                      validator: (value) {
                        final number = int.tryParse(value ?? '');
                        return number == null || number < 1 || number > 720
                            ? _t.hoursRangeError : null;
                      },
                    ),
                    TextFormField(
                      controller: usesController,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: _t.maximumUses),
                      validator: (value) {
                        final number = int.tryParse(value ?? '');
                        return number == null || number < 1 || number > 500
                            ? _t.usesRangeError : null;
                      },
                    ),
                  ]),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.cancel)),
                  FilledButton(
                    onPressed: () {
                      if (formKey.currentState!.validate()) {
                        Navigator.pop(dialogContext, [
                          int.parse(expiryController.text),
                          int.parse(usesController.text),
                        ]);
                      }
                    },
                    child: Text(_t.createCode),
                  ),
                ],
              ),
            );
            expiryController.dispose();
            usesController.dispose();
            if (values == null || !sheetContext.mounted) return;

            try {
              final token = isGroup
                  ? await MessagingService.createGroupInvite(
                      conversationId, expiresInHours: values[0], maxUses: values[1])
                  : await MessagingService.createChannelInvite(
                conversationId,
                expiresInHours: values[0],
                maxUses: values[1],
              );
              if (!sheetContext.mounted) return;
              await showDialog<void>(
                context: sheetContext,
                builder: (dialogContext) => AlertDialog(
                  title: Text(_t.inviteCodeReady),
                  content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(isGroup
                        ? _t.inviteLinkExpiryHint
                        : _t.inviteCodeOneTimeHint),
                    const SizedBox(height: 12),
                    SelectableText(
                      isGroup ? 'homagram://group/$token' : token,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(width: double.infinity, child: OutlinedButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: isGroup ? 'homagram://group/$token' : token));
                        if (dialogContext.mounted) {
                          ScaffoldMessenger.of(dialogContext).showSnackBar(
                            SnackBar(content: Text(_t.inviteCodeCopied)),
                          );
                        }
                      },
                      icon: const Icon(Icons.copy_rounded),
                      label: Text(isGroup ? _t.copyInviteLink : _t.copyCode),
                    )),
                  ]),
                  actions: [
                    FilledButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.close)),
                  ],
                ),
              );
              await reload();
            } catch (_) {
              if (sheetContext.mounted) {
                ScaffoldMessenger.of(sheetContext).showSnackBar(
                  SnackBar(content: Text(_t.inviteCodeCreateFailed)),
                );
              }
            }
          }

          Future<void> revokeInvite(String inviteId) async {
            final confirmed = await showDialog<bool>(
              context: sheetContext,
              builder: (dialogContext) => AlertDialog(
                title: Text(_t.revokeInviteCodeTitle),
                content: Text(_t.revokeInviteCodeExplanation),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(_t.cancel)),
                  FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(_t.revoke)),
                ],
              ),
            );
            if (confirmed != true || !sheetContext.mounted) return;
            try {
              if (isGroup) {
                await MessagingService.revokeGroupInvite(inviteId);
              } else {
                await MessagingService.revokeChannelInvite(inviteId);
              }
              await reload();
            } catch (_) {
              if (sheetContext.mounted) {
                ScaffoldMessenger.of(sheetContext).showSnackBar(
                  SnackBar(content: Text(_t.inviteCodeRevokeFailed)),
                );
              }
            }
          }

          String statusLabel(String status) => switch (status) {
            'active' => _t.active,
            'revoked' => _t.revoked,
            'expired' => _t.expired,
            'exhausted' => _t.limitReached,
            _ => _t.unknown,
          };

          return SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * .72,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(isGroup ? _t.manageGroupInviteLinks : _t.manageChannelInviteCodes, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SizedBox(width: double.infinity, child: FilledButton.icon(
                  onPressed: createInvite,
                  icon: const Icon(Icons.add_link_rounded),
                  label: Text(isGroup ? _t.createGroupInviteLink : _t.createChannelInviteCode),
                )),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: loading
                    ? const Center(child: CircularProgressIndicator())
                    : loadError != null
                        ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(loadError!),
                            TextButton(onPressed: reload, child: Text(_t.retry)),
                          ]))
                        : invites.isEmpty
                            ? Center(child: Text(_t.noInviteCodesYet))
                            : ListView.separated(
                                itemCount: invites.length,
                                separatorBuilder: (_, __) => const Divider(height: 1),
                                itemBuilder: (ctx, index) {
                                  final invite = invites[index];
                                  final status = invite['invite_status'] as String? ?? '';
                                  final expires = DateTime.tryParse(invite['expires_at'] as String? ?? '');
                                  final expiryText = expires == null
                                      ? _t.expirationUnknown
                                      : _t.expirationLabel(expires.toLocal().toString().substring(0, 16));
                                  return ListTile(
                                    leading: Icon(
                                      status == 'active' ? Icons.key_rounded : Icons.key_off_rounded,
                                      color: status == 'active' ? Theme.of(ctx).colorScheme.primary : Theme.of(ctx).colorScheme.onSurfaceVariant,
                                    ),
                                    title: Text(statusLabel(status), style: const TextStyle(fontWeight: FontWeight.w800)),
                                    subtitle: Text(_t.usesOfLimit('${invite['use_count']}', '$expiryText')),
                                    trailing: status == 'active'
                                        ? IconButton(
                                            tooltip: _t.revokeTooltip,
                                            onPressed: () => revokeInvite(invite['id'] as String),
                                            icon: const Icon(Icons.block_rounded),
                                          )
                                        : null,
                                  );
                                },
                              ),
              ),
            ]),
          );
        },
      ),
    );
  }

  Future<void> _showGroupPermissions(
    String conversationId,
    Map<String, dynamic> initial,
  ) async {
    var membersCanSendMessages = initial['members_can_send_messages'] as bool? ?? true;
    var membersCanSendMedia = initial['members_can_send_media'] as bool? ?? true;
    var membersCanAddMembers = initial['members_can_add_members'] as bool? ?? false;
    var adminsCanChangeInfo = initial['admins_can_change_info'] as bool? ?? true;
    var adminsCanManageMembers = initial['admins_can_manage_members'] as bool? ?? true;
    var slowModeSeconds = initial['slow_mode_seconds'] as int? ?? 0;
    final values = await showDialog<List<dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(_t.groupPermissions),
          content: SizedBox(
            width: MediaQuery.sizeOf(dialogContext).width * .82,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Align(alignment: Alignment.centerRight,
                  child: Text(_t.memberPermissions, style: TextStyle(fontWeight: FontWeight.w900))),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_t.sendTextMessages),
                  value: membersCanSendMessages,
                  onChanged: (v) => setDialogState(() => membersCanSendMessages = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_t.sendImagesFiles),
                  value: membersCanSendMedia,
                  onChanged: (v) => setDialogState(() => membersCanSendMedia = v),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(_t.groupSlowMode,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_t.groupSlowModeDescription,
                        style: Theme.of(dialogContext).textTheme.bodySmall),
                      const SizedBox(height: 6),
                      DropdownButton<int>(
                        isExpanded: true,
                        value: slowModeSeconds,
                        items: [
                          DropdownMenuItem(value: 0, child: Text(_t.slowModeOff)),
                          for (final seconds in [5, 10, 15, 30, 60])
                            DropdownMenuItem(
                              value: seconds,
                              child: Text(_t.slowModeSeconds(seconds)),
                            ),
                        ],
                        onChanged: (value) {
                          if (value != null) setDialogState(() => slowModeSeconds = value);
                        },
                      ),
                    ],
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_t.addNewMembers),
                  subtitle: Text(_t.membersCanInviteHint),
                  value: membersCanAddMembers,
                  onChanged: (v) => setDialogState(() => membersCanAddMembers = v),
                ),
                const Divider(height: 22),
                Align(alignment: Alignment.centerRight,
                  child: Text(_t.adminPrivileges, style: TextStyle(fontWeight: FontWeight.w900))),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_t.editGroupNameDescriptionPhoto),
                  value: adminsCanChangeInfo,
                  onChanged: (v) => setDialogState(() => adminsCanChangeInfo = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_t.manageMembersInviteLinks),
                  value: adminsCanManageMembers,
                  onChanged: (v) => setDialogState(() => adminsCanManageMembers = v),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.cancel)),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, [
                membersCanSendMessages, membersCanSendMedia, membersCanAddMembers,
                adminsCanChangeInfo, adminsCanManageMembers, slowModeSeconds,
              ]),
              child: Text(_t.savePermissions),
            ),
          ],
        ),
      ),
    );
    if (values == null || !mounted) return;
    try {
      await MessagingService.updateGroupPermissions(
        conversationId: conversationId,
        membersCanSendMessages: values[0],
        membersCanSendMedia: values[1],
        membersCanAddMembers: values[2],
        adminsCanChangeInfo: values[3],
        adminsCanManageMembers: values[4],
      );
      await MessagingService.updateGroupSlowMode(
        conversationId: conversationId,
        seconds: values[5] as int,
      );
      if (conversationId == widget.conversationId) {
        setState(() => _slowModeSeconds = values[5] as int);
      }
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.groupPermissionsUpdated)),
      );
    } catch (error) {
      debugPrint('Group permissions update failed: $error');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.groupPermissionsSaveFailed)),
      );
    }
  }

  Future<void> _showSharedMedia() async {
    try {
      final rows = await Supabase.instance.client
          .from('message_attachments')
          .select('id,message_id,mime_type,file_name,storage_path,size_bytes,created_at')
          .eq('conversation_id', widget.conversationId)
          .order('created_at', ascending: false)
          .limit(120);
      final items = await Future.wait(rows.map((row) async {
        final item = Map<String, dynamic>.from(row);
        final path = item['storage_path'] as String?;
        if (path != null && path.isNotEmpty) {
          try {
            item['signed_url'] = await Supabase.instance.client.storage
                .from('chat-media').createSignedUrl(path, 900);
          } catch (error) {
            debugPrint('Shared media URL unavailable: $error');
          }
        }
        return item;
      }));
      if (!mounted) return;
      final isPersian = Localizations.localeOf(context).languageCode == 'fa';
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheetContext) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .78,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
                child: Row(children: [
                  const Icon(Icons.photo_library_outlined),
                  const SizedBox(width: 10),
                  Expanded(child: Text(
                    isPersian ? 'رسانه‌های اشتراکی' : 'Shared media',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                  )),
                  Text('${items.length}', style: TextStyle(
                    color: Theme.of(sheetContext).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  )),
                ]),
              ),
              const Divider(height: 1),
              Expanded(
                child: items.isEmpty
                    ? Center(child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.photo_library_outlined, size: 42,
                            color: Theme.of(sheetContext).colorScheme.onSurfaceVariant),
                          const SizedBox(height: 10),
                          Text(isPersian ? 'هنوز رسانه‌ای در این گفتگو ارسال نشده' : 'No media shared yet'),
                        ],
                      ))
                    : GridView.builder(
                        padding: const EdgeInsets.all(12),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                          childAspectRatio: .82,
                        ),
                        itemCount: items.length,
                        itemBuilder: (context, index) {
                          final item = items[index];
                          final mime = item['mime_type'] as String? ?? '';
                          final url = item['signed_url'] as String?;
                          final isImage = mime.startsWith('image/');
                          final isVideo = mime.startsWith('video/');
                          return Material(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(14),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => showDialog<void>(
                                context: context,
                                builder: (dialogContext) => Dialog(
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: _attachmentPreview(item),
                                  ),
                                ),
                              ),
                              child: Column(
                                children: [
                                  Expanded(
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        if (isImage && url != null)
                                          Image.network(url, fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) => const Center(
                                              child: Icon(Icons.broken_image_outlined, size: 32))),
                                        if (!isImage)
                                          Center(child: Icon(
                                            isVideo ? Icons.play_circle_outline_rounded
                                                : mime.startsWith('audio/') ? Icons.graphic_eq_rounded
                                                : Icons.insert_drive_file_outlined,
                                            size: 38,
                                          )),
                                        if (isVideo)
                                          const Center(child: Icon(Icons.play_circle_fill_rounded,
                                            color: Colors.white, size: 38)),
                                      ],
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
                                    child: Text(
                                      (item['file_name'] as String?) ?? (isVideo
                                        ? (isPersian ? 'ویدیو' : 'Video')
                                        : isImage ? (isPersian ? 'تصویر' : 'Image')
                                        : (isPersian ? 'فایل' : 'File')),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.labelSmall,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      debugPrint('Shared media load failed: $error');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Localizations.localeOf(context).languageCode == 'fa'
          ? 'بارگذاری رسانه‌های گفتگو ناموفق بود'
          : 'Could not load shared media')),
      );
    }
  }

  Future<void> _showConversationInfo() async {
    try {
      // Fetch the conversation row separately from its optional channel row.
      // A nested PostgREST relationship can fail for group/direct conversations.
      final info = await Supabase.instance.client.from('conversations')
          .select('kind,title,photo_path,description,is_public,public_slug,members_can_send_messages,members_can_send_media,members_can_add_members,admins_can_change_info,admins_can_manage_members,slow_mode_seconds')
          .eq('id', widget.conversationId).single();
      final isGroup = info['kind'] == 'group';
      final isChannel = info['kind'] == 'channel';
      var channelData = <String, dynamic>{};
      if (isChannel) {
        try {
          final channelRow = await Supabase.instance.client.from('channels')
              .select('slug,description,is_public,members_can_post,members_can_send_media')
              .eq('conversation_id', widget.conversationId).maybeSingle();
          if (channelRow != null) {
            channelData = Map<String, dynamic>.from(channelRow);
          }
        } catch (error) {
          // Keep the information sheet available even if optional channel
          // settings cannot be loaded for this member/session.
          debugPrint('Channel settings unavailable: $error');
        }
      }
      var members = <Map<String, dynamic>>[];
      try {
        members = await MessagingService.loadConversationMembers(widget.conversationId);
      } catch (error) {
        // A member/profile lookup must not hide the conversation profile.
        debugPrint('Conversation members unavailable: $error');
      }
      String? infoPhotoUrl = _conversationPhotoUrl;
      final photoPath = info['photo_path'] as String?;
      if (photoPath != null && photoPath.isNotEmpty) {
        try {
          infoPhotoUrl = await Supabase.instance.client.storage
              .from('conversation-photos').createSignedUrl(photoPath, 3600);
        } catch (error) {
          debugPrint('Conversation photo URL refresh failed: $error');
        }
      }
      if (mounted && infoPhotoUrl != _conversationPhotoUrl) {
        setState(() => _conversationPhotoUrl = infoPhotoUrl);
      }
      final description = (isChannel
              ? channelData['description']
              : info['description']) as String? ?? '';
      if (!mounted) return;
      String myRole = 'member';
      try {
        final ownMembership = await Supabase.instance.client
            .from('conversation_members')
            .select('role')
            .eq('conversation_id', widget.conversationId)
            .eq('user_id', _myId)
            .isFilter('left_at', null)
            .maybeSingle();
        myRole = ownMembership?['role'] as String? ?? 'member';
      } catch (error) {
        debugPrint('Current conversation role unavailable: $error');
        for (final member in members) {
          if (member['user_id'] == _myId) {
            myRole = member['role'] as String? ?? 'member';
            break;
          }
        }
      }
      final canManage = myRole == 'owner' || myRole == 'admin';
      final canManageMembers = isGroup
          ? myRole == 'owner' || (myRole == 'admin' && info['admins_can_manage_members'] == true)
          : canManage;
      final canChangeInfo = isGroup
          ? myRole == 'owner' || (myRole == 'admin' && info['admins_can_change_info'] == true)
          : canManage;
      final canAddMembers = isGroup
          ? canManageMembers || (myRole == 'member' && info['members_can_add_members'] == true)
          : canManage;

      Future<void> manageMember(String targetId, String action) async {
        if (isChannel) {
          await MessagingService.manageChannelMember(widget.conversationId, targetId, action);
        } else {
          await MessagingService.manageGroupMember(widget.conversationId, targetId, action);
        }
        members = await MessagingService.loadConversationMembers(widget.conversationId);
      }

      final isDirect = !isGroup && !isChannel;
      final heroTitle = isDirect
          ? (_peerDisplayName ?? widget.title)
          : ((info['title'] as String?) ?? (isChannel ? _t.channel : _t.group));
      final heroPhotoUrl = isDirect ? (_peerAvatarUrl ?? infoPhotoUrl) : infoPhotoUrl;
      final memberCount = members.length;
      final isPersianUi = Localizations.localeOf(context).languageCode == 'fa';

      await showModalBottomSheet<void>(
        context: context, isScrollControlled: true, useSafeArea: true,
        showDragHandle: true, backgroundColor: Theme.of(context).colorScheme.surface,
        builder: (sheetContext) => StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final sheetMedia = MediaQuery.of(sheetContext);
            final availableHeight = sheetMedia.size.height -
                sheetMedia.viewInsets.bottom -
                sheetMedia.padding.top -
                12;
            return SizedBox(
            height: availableHeight.clamp(280.0, sheetMedia.size.height * .96),
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.only(
                bottom: sheetMedia.viewInsets.bottom > 0 ? 20 : sheetMedia.padding.bottom + 16,
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
                child: Column(children: [
                  Container(
                    width: 46, height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(sheetContext).colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  const SizedBox(height: 18),
                  CircleAvatar(
                    radius: 39,
                    backgroundColor: Theme.of(sheetContext).colorScheme.primaryContainer,
                    backgroundImage: heroPhotoUrl == null ? null : NetworkImage(heroPhotoUrl),
                    child: heroPhotoUrl == null
                        ? Icon(isChannel ? Icons.campaign_outlined
                            : isGroup ? Icons.groups_rounded : Icons.person_outline_rounded,
                            size: 34)
                        : null,
                  ),
                  const SizedBox(height: 12),
                  Text(heroTitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 5),
                  Text(
                    isDirect
                        ? (isPersianUi ? 'گفتگوی خصوصی' : 'Private conversation')
                        : isPersianUi
                            ? '$memberCount عضو'
                            : '$memberCount members',
                    style: TextStyle(
                      color: Theme.of(sheetContext).colorScheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 16),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _selectChatTheme,
                      icon: Icon(Icons.palette_outlined, color: _chatAccent),
                      label: Text(isPersianUi ? 'شخصی‌سازی تم گفتگو' : 'Customize chat theme'),
                    ),
                  ),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _showSharedMedia,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: Text(isPersianUi ? 'رسانه‌ها' : 'Media'),
                    )),
                    const SizedBox(width: 10),
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _searchMessages,
                      icon: const Icon(Icons.search_rounded),
                      label: Text(isPersianUi ? 'جست‌وجو' : 'Search'),
                    )),
                  ]),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    reverse: true,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if ((isGroup || isChannel) && canChangeInfo)
                    IconButton(
                      tooltip: isChannel ? _t.changeChannelPhoto : _t.changeGroupPhoto,
                      icon: const Icon(Icons.camera_alt_outlined),
                      onPressed: () async {
                        try {
                          final picked = await _picker.pickImage(
                            source: ImageSource.gallery,
                            imageQuality: 88,
                            maxWidth: 1440,
                            maxHeight: 1440,
                          );
                          if (picked == null) return;
                          final extension = picked.name.split('.').last.toLowerCase();
                          final mimeType = switch (extension) {
                            'png' => 'image/png',
                            'webp' => 'image/webp',
                            _ => 'image/jpeg',
                          };
                          final url = await MessagingService.uploadConversationPhoto(
                            conversationId: widget.conversationId,
                            bytes: await picked.readAsBytes(),
                            extension: const ['jpg', 'jpeg', 'png', 'webp'].contains(extension)
                                ? extension : 'jpg',
                            mimeType: mimeType,
                          );
                          if (!mounted) return;
                          infoPhotoUrl = url;
                          setState(() => _conversationPhotoUrl = url);
                          if (sheetContext.mounted) setSheetState(() {});
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(isChannel
                                ? _t.channelPhotoUpdated
                                : _t.groupPhotoUpdated)),
                          );
                        } catch (error) {
                          debugPrint('Conversation photo update failed: $error');
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.photoChangeFailed)),
                          );
                        }
                      },
                    ),
                  if (isGroup && myRole == 'owner')
                    IconButton(
                      tooltip: _t.groupPublicSettings,
                      icon: const Icon(Icons.public_rounded),
                      onPressed: () async {
                        final slugController = TextEditingController(text: info['public_slug'] as String? ?? '');
                        final descriptionController = TextEditingController(text: description);
                        var isPublic = info['is_public'] == true;
                        final values = await showDialog<Map<String, dynamic>>(
                          context: context,
                          builder: (dialogContext) => StatefulBuilder(
                            builder: (dialogContext, setDialogState) => AlertDialog(
                              title: Text(_t.groupDiscoverability),
                              content: SingleChildScrollView(child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    value: isPublic,
                                    onChanged: (value) => setDialogState(() => isPublic = value),
                                    title: Text(isPublic ? _t.publicGroup : _t.privateGroup),
                                    subtitle: Text(isPublic
                                      ? _t.groupPublicDiscoverable
                                      : _t.groupPrivateAccessHint),
                                  ),
                                  if (isPublic) ...[
                                    TextField(
                                      controller: slugController,
                                      maxLength: 32,
                                      textDirection: TextDirection.ltr,
                                      decoration: InputDecoration(
                                        labelText: _t.publicId,
                                        prefixText: '@',
                                        helperText: _t.publicIdHelper,
                                      ),
                                    ),
                                    TextField(
                                      controller: descriptionController,
                                      maxLength: 500,
                                      maxLines: 3,
                                      decoration: InputDecoration(labelText: _t.publicDescription),
                                    ),
                                  ],
                                ],
                              )),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.cancel)),
                                FilledButton(
                                  onPressed: () {
                                    if (isPublic && !RegExp(r'^[a-zA-Z0-9_]{3,32}$').hasMatch(slugController.text.trim())) {
                                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                                        SnackBar(content: Text(_t.publicIdRulesError)),
                                      );
                                      return;
                                    }
                                    Navigator.pop(dialogContext, {
                                      'isPublic': isPublic,
                                      'slug': slugController.text,
                                      'description': descriptionController.text,
                                    });
                                  },
                                  child: Text(_t.save),
                                ),
                              ],
                            ),
                          ),
                        );
                        slugController.dispose();
                        descriptionController.dispose();
                        if (values == null) return;
                        try {
                          await MessagingService.updateGroupDiscoverySettings(
                            conversationId: widget.conversationId,
                            isPublic: values['isPublic'] as bool,
                            slug: values['slug'] as String,
                            description: values['description'] as String,
                          );
                          await _loadConversationMetadata();
                          if (mounted) setState(() {});
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(values['isPublic'] == true
                              ? _t.groupPublishedToDiscovery
                              : _t.groupRemovedFromDiscovery)),
                          );
                        } catch (_) {
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.groupPublicSettingsSaveFailed)),
                          );
                        }
                      },
                    ),
                  if ((isGroup || isChannel) && canChangeInfo)
                    IconButton(
                      tooltip: isChannel ? _t.editChannelDetails : _t.editGroupInfo,
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () async {
                        final titleController = TextEditingController(text: info['title'] as String? ?? '');
                        final slugController = TextEditingController(text: channelData['slug'] as String? ?? '');
                        final descriptionController = TextEditingController(text: description);
                        final values = await showDialog<List<String>>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text(isChannel ? _t.channelInfo : _t.groupInfo),
                            content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
                              TextField(controller: titleController, maxLength: 100,
                                decoration: InputDecoration(labelText: _t.name)),
                              if (isChannel)
                                TextField(controller: slugController, maxLength: 32,
                                  decoration: InputDecoration(labelText: _t.identifier, prefixText: '@')),
                              TextField(controller: descriptionController, maxLength: 500, maxLines: 3,
                                decoration: InputDecoration(
                                  labelText: _t.description,
                                  hintText: _t.writeAboutGroupChannel,
                                )),
                            ])),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t.cancel)),
                              FilledButton(onPressed: () => Navigator.pop(ctx, [
                                titleController.text, slugController.text, descriptionController.text,
                              ]), child: Text(_t.save)),
                            ],
                          ),
                        );
                        titleController.dispose();
                        slugController.dispose();
                        descriptionController.dispose();
                        if (values == null || values[0].trim().isEmpty) return;
                        if (isChannel) {
                          if (!RegExp(r'^[a-zA-Z0-9_]{3,32}$').hasMatch(values[1].trim())) {
                            if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(_t.publicIdRulesError)),
                            );
                            return;
                          }
                          await MessagingService.updateChannelDetails(
                            conversationId: widget.conversationId,
                            title: values[0], slug: values[1], description: values[2],
                          );
                        } else {
                          await MessagingService.updateGroupDetails(
                            conversationId: widget.conversationId,
                            title: values[0],
                            description: values[2],
                          );
                        }
                        if (mounted) setState(() {});
                        await _loadConversationMetadata();
                        if (sheetContext.mounted) Navigator.pop(sheetContext);
                      },
                    ),
                  if (isChannel && myRole == 'owner' && !_isVerifiedChannel)
                    IconButton(
                      tooltip: 'درخواست تیک آبی کانال',
                      icon: const Icon(Icons.verified_outlined, color: Color(0xFF1687F8)),
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => VerificationRequestScreen(conversationId: widget.conversationId),
                      )),
                    ),
                  if (isChannel && canManage)
                    IconButton(
                      tooltip: _t.memberPermissionSettings,
                      icon: const Icon(Icons.tune_rounded),
                      onPressed: () async {
                        var canPost = channelData['members_can_post'] as bool? ?? true;
                        var canSendMedia = channelData['members_can_send_media'] as bool? ?? true;
                        final values = await showDialog<List<bool>>(
                          context: context,
                          builder: (dialogContext) => StatefulBuilder(
                            builder: (dialogContext, setDialogState) => AlertDialog(
                              title: Text(_t.regularMemberPermissions),
                              content: Column(mainAxisSize: MainAxisSize.min, children: [
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(_t.sendTextMessages),
                                  subtitle: Text(_t.regularMembersCanSendText),
                                  value: canPost,
                                  onChanged: (value) => setDialogState(() => canPost = value),
                                ),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(_t.sendMediaFiles),
                                  subtitle: Text(_t.regularMembersCanSendMedia),
                                  value: canSendMedia,
                                  onChanged: (value) => setDialogState(() => canSendMedia = value),
                                ),
                                const SizedBox(height: 4),
                                Text(_t.channelAdminsAlwaysCanSend,
                                  style: TextStyle(fontSize: 12)),
                              ]),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(_t.cancel)),
                                FilledButton(onPressed: () => Navigator.pop(dialogContext, [canPost, canSendMedia]),
                                  child: Text(_t.saveSettings)),
                              ],
                            ),
                          ),
                        );
                        if (values == null) return;
                        try {
                          await MessagingService.updateChannelMemberPermissions(
                            conversationId: widget.conversationId,
                            membersCanPost: values[0],
                            membersCanSendMedia: values[1],
                          );
                          channelData['members_can_post'] = values[0];
                          channelData['members_can_send_media'] = values[1];
                          if (sheetContext.mounted) setSheetState(() {});
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.memberPermissionsUpdated)),
                          );
                        } catch (_) {
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.memberPermissionsSaveFailed)),
                          );
                        }
                      },
                    ),
                  if (isChannel && canManage)
                    IconButton(
                      tooltip: isPersianUi ? 'خوشامدگویی و واکنش‌ها' : 'Welcome & reactions',
                      icon: const Icon(Icons.waving_hand_outlined),
                      onPressed: () => _showChannelEngagementSettings(widget.conversationId),
                    ),
                  if (isChannel && canManage)
                    IconButton(
                      tooltip: isPersianUi ? 'آمار کانال' : 'Channel statistics',
                      icon: const Icon(Icons.analytics_outlined),
                      onPressed: () => _showChannelStatistics(
                        widget.conversationId, memberCount,
                      ),
                    ),
                  if (isChannel && canManage)
                    IconButton(
                      tooltip: _t.channelActivityHistory,
                      icon: const Icon(Icons.history_rounded),
                      onPressed: () => _showChannelAuditLogs(widget.conversationId),
                    ),
                  if ((isChannel && canManage && channelData['is_public'] == false) ||
                      (isGroup && canManageMembers))
                    IconButton(
                      tooltip: isGroup ? _t.manageGroupInviteLinks : _t.manageChannelInviteCodes,
                      icon: const Icon(Icons.key_rounded),
                      onPressed: () => _manageConversationInvites(
                        widget.conversationId, isGroup: isGroup,
                      ),
                    ),
                  if (isGroup && myRole == 'owner')
                    IconButton(
                      tooltip: _t.groupPermissions,
                      icon: const Icon(Icons.tune_rounded),
                      onPressed: () => _showGroupPermissions(widget.conversationId, info),
                    ),
                  if ((isGroup || isChannel) && canAddMembers)
                    IconButton(
                      tooltip: _t.addMember, icon: const Icon(Icons.person_add_alt_1_rounded),
                      onPressed: () async {
                        final queryController = TextEditingController();
                        final query = await showDialog<String>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text(_t.addMember),
                            content: TextField(controller: queryController, autofocus: true,
                              decoration: InputDecoration(hintText: _t.username)),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t.cancel)),
                              FilledButton(onPressed: () => Navigator.pop(ctx, queryController.text),
                                child: Text(_t.search)),
                            ],
                          ),
                        );
                        queryController.dispose();
                        if (query == null || query.trim().length < 2) return;
                        final users = await MessagingService.searchUsers(query);
                        if (!mounted) return;
                        final selected = await showModalBottomSheet<Map<String, dynamic>>(
                          context: context, showDragHandle: true,
                          builder: (ctx) => ListView(
                            shrinkWrap: true,
                            children: users.map((user) => ListTile(
                              leading: CircleAvatar(
                                backgroundImage: user['avatar_url'] is String
                                    ? NetworkImage(user['avatar_url'] as String) : null,
                                child: user['avatar_url'] is String
                                    ? null : const Icon(Icons.person_outline),
                              ),
                              title: Text(user['display_name'] as String? ?? user['username'] as String),
                              subtitle: Text('@${user['username']}'),
                              onTap: () => Navigator.pop(ctx, user),
                            )).toList(),
                          ),
                        );
                        if (selected == null) return;
                        try {
                          await manageMember(selected['id'] as String, 'add');
                          if (sheetContext.mounted) setSheetState(() {});
                        } catch (error) {
                          debugPrint('Add conversation member failed: $error');
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.addMemberFailed)),
                          );
                        }
                      },
                    ),

                    ]),
                  ),
                ),
              ),
              if (description.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      description,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        color: Theme.of(sheetContext).colorScheme.onSurfaceVariant,
                        height: 1.6,
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    isPersianUi ? (isDirect ? 'اطلاعات گفتگو' : 'اعضای گفتگو')
                        : (isDirect ? 'Conversation details' : 'Conversation members'),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: Theme.of(sheetContext).colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: members.length,
                  itemBuilder: (ctx, index) {
                    final member = members[index];
                    final role = member['role'] as String? ?? 'member';
                    final isMe = member['user_id'] == _myId;
                    final canAct = (isGroup || isChannel) && !isMe &&
                        ((myRole == 'owner' && role != 'owner') ||
                         (myRole == 'admin' && role == 'member' &&
                          (!isGroup || info['admins_can_manage_members'] == true)));
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundImage: member['avatar_url'] is String
                            ? NetworkImage(member['avatar_url'] as String) : null,
                        child: member['avatar_url'] is String
                            ? null : const Icon(Icons.person_outline_rounded),
                      ),
                      title: Text(member['display_name'] as String? ?? ''),
                      subtitle: Text('@${member['username']} • ${role == 'owner' ? _t.owner : role == 'admin' ? _t.admin : _t.member}'),
                      trailing: canAct
                          ? PopupMenuButton<String>(
                              onSelected: (action) async {
                                if (action == 'transfer') {
                                  final displayName = member['display_name'] as String? ?? member['username'] as String? ?? _t.thisMember;
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (dialogContext) => AlertDialog(
                                      title: Text(_t.transferChannelOwnership),
                                      content: Text(_t.transferOwnershipConfirm(displayName)),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(_t.cancel)),
                                        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(_t.confirmTransfer)),
                                      ],
                                    ),
                                  );
                                  if (confirmed != true) return;
                                  try {
                                    await MessagingService.transferChannelOwnership(
                                      conversationId: widget.conversationId,
                                      newOwnerUserId: member['user_id'] as String,
                                    );
                                    if (sheetContext.mounted) Navigator.pop(sheetContext);
                                    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text(_t.channelOwnershipTransferredSuccess)),
                                    );
                                  } catch (_) {
                                    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text(_t.ownershipTransferFailed)),
                                    );
                                  }
                                  return;
                                }
                                try {
                                  await manageMember(member['user_id'] as String, action);
                                  if (sheetContext.mounted) setSheetState(() {});
                                } catch (error) {
                                  debugPrint('Group member action failed: $error');
                                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(_t.memberActionFailed)),
                                  );
                                }
                              },
                              itemBuilder: (_) => [
                                if (myRole == 'owner' && role == 'member')
                                  PopupMenuItem(value: 'promote', child: Text(_t.promoteToAdmin)),
                                if (myRole == 'owner' && role == 'admin')
                                  PopupMenuItem(value: 'demote', child: Text(_t.demoteToMember)),
                                if (isChannel && myRole == 'owner' && role != 'owner')
                                  PopupMenuItem(value: 'transfer', child: Text(_t.transferChannelOwnershipMenu)),
                                if (role != 'owner' && (myRole == 'owner' || role == 'member'))
                                  PopupMenuItem(value: 'remove', child: Text(isChannel ? _t.removeFromChannel : _t.removeFromGroup)),
                              ],
                            )
                          : role == 'owner' ? const Icon(Icons.verified_rounded, size: 18) : null,
                    );
                  },
                ),
              if ((isGroup || isChannel) && myRole == 'owner' && !_isSystemChannel)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Theme.of(sheetContext).colorScheme.error,
                        side: BorderSide(color: Theme.of(sheetContext).colorScheme.error.withValues(alpha: .55)),
                      ),
                      icon: const Icon(Icons.delete_forever_outlined),
                      label: Text(isGroup ? _t.deleteGroupForEveryone : _t.deleteChannelForEveryone),
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: sheetContext,
                          builder: (dialogContext) => AlertDialog(
                            title: Text(isGroup ? _t.deleteGroup : _t.deleteChannel),
                            content: Text(
                              _t.deleteCommunityConfirm(isGroup ? _t.group : _t.channelInfo),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dialogContext, false),
                                child: Text(_t.cancel),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: Theme.of(dialogContext).colorScheme.error,
                                ),
                                onPressed: () => Navigator.pop(dialogContext, true),
                                child: Text(_t.deleteForEveryone),
                              ),
                            ],
                          ),
                        );
                        if (confirmed != true) return;
                        try {
                          await MessagingService.deleteOwnedCommunity(widget.conversationId);
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                          if (mounted) Navigator.pop(context);
                        } catch (error) {
                          debugPrint('Delete owned community failed: $error');
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.deleteCommunityFailed)),
                          );
                        }
                      },
                    ),
                  ),
                ),
              if (!isGroup && !isChannel && _peerUserId != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: sheetContext,
                          builder: (dialogContext) => AlertDialog(
                            title: Text(_t.adminCommunityBlock),
                            content: const Text('این کاربر دیگر نمی‌تواند با شما گفتگو کند.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(_t.cancel)),
                              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(_t.adminCommunityBlock)),
                            ],
                          ),
                        );
                        if (confirmed != true) return;
                        try {
                          await Supabase.instance.client.from('user_blocks').insert({
                            'blocker_id': _myId, 'blocked_id': _peerUserId,
                          });
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                          if (mounted) Navigator.pop(context);
                        } catch (error) {
                          debugPrint('Block chat peer failed: $error');
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.memberActionFailed)),
                          );
                        }
                      },
                      icon: const Icon(Icons.block_rounded),
                      label: Text(_t.adminCommunityBlock),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(foregroundColor: Theme.of(sheetContext).colorScheme.error),
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: sheetContext,
                          builder: (dialogContext) => AlertDialog(
                            title: Text(_t.delete),
                            content: const Text('این گفتگو فقط از فهرست گفتگوهای شما حذف می‌شود.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(_t.cancel)),
                              FilledButton(
                                style: FilledButton.styleFrom(backgroundColor: Theme.of(dialogContext).colorScheme.error),
                                onPressed: () => Navigator.pop(dialogContext, true), child: Text(_t.delete),
                              ),
                            ],
                          ),
                        );
                        if (confirmed != true) return;
                        try {
                          await MessagingService.leaveConversation(widget.conversationId);
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                          if (mounted) Navigator.pop(context);
                        } catch (error) {
                          debugPrint('Delete direct conversation failed: $error');
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(_t.deleteCommunityFailed)),
                          );
                        }
                      },
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: Text(_t.delete),
                    )),
                  ]),
                ),
              if (!_isSystemChannel)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: SizedBox(width: double.infinity, child: OutlinedButton.icon(
                      onPressed: () async {
                        await MessagingService.leaveConversation(widget.conversationId);
                        if (sheetContext.mounted) Navigator.pop(sheetContext);
                        if (mounted) Navigator.pop(context);
                      },
                      icon: const Icon(Icons.logout_rounded),
                      label: Text(isChannel ? _t.leaveChannel : isGroup ? _t.leaveGroup : _t.leaveConversation),
                    )),
                  ),
                ),
              ]),
            ),
          );
          },
        ),
      );
    } catch (error) {
      debugPrint('Conversation info sheet failed: $error');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.conversationInfoLoadFailed)),
      );
    }
  }

  Future<Uint8List?> _downloadAttachmentBytes(Map<String, dynamic> attachment) async {
    final path = attachment['storage_path'] as String?;
    if (path == null || path.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.filePathUnavailable)),
      );
      return null;
    }
    return Supabase.instance.client.storage.from('chat-media').download(path);
  }

  Future<void> _downloadImageAttachment(Map<String, dynamic> attachment) async {
    try {
      final bytes = await _downloadAttachmentBytes(attachment);
      if (bytes == null) return;
      await Gal.putImageBytes(bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.imageSavedToGallery)),
      );
    } catch (error) {
      debugPrint('Save chat image failed: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.imageSaveFailed)),
      );
    }
  }

  Future<void> _downloadVideoAttachment(Map<String, dynamic> attachment) async {
    try {
      final bytes = await _downloadAttachmentBytes(attachment);
      if (bytes == null) return;
      final name = (attachment['file_name'] as String?)?.trim();
      final fileName = name == null || name.isEmpty ? 'HomaGram-video.mp4' : name;
      final savedPath = await FilePicker.saveFile(
        fileName: fileName,
        bytes: bytes,
      );
      if (!mounted || savedPath == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.videoSaved)),
      );
    } catch (error) {
      debugPrint('Save chat video failed: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.videoDownloadFailed)),
      );
    }
  }

  Future<void> _downloadFileAttachment(Map<String, dynamic> attachment) async {
    try {
      final bytes = await _downloadAttachmentBytes(attachment);
      if (bytes == null) return;
      final name = (attachment['file_name'] as String?)?.trim();
      final fileName = name == null || name.isEmpty ? 'HomaGram-file' : name;
      final savedPath = await FilePicker.saveFile(
        fileName: fileName,
        bytes: bytes,
      );
      if (!mounted || savedPath == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.fileSaved)),
      );
    } catch (error) {
      debugPrint('Save chat file failed: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.fileDownloadFailed)),
      );
    }
  }

  Future<void> _openTimedImage(Map<String, dynamic> attachment) async {
    var protectionEnabled = false;
    try {
      await ScreenProtector.preventScreenshotOn();
      protectionEnabled = true;
      if (Platform.isAndroid) {
        await ScreenProtector.protectDataLeakageOn();
      } else if (Platform.isIOS) {
        await ScreenProtector.protectDataLeakageWithBlur();
      }
      final response = await Supabase.instance.client.rpc(
        'open_timed_image',
        params: {'p_attachment_id': attachment['id']},
      );
      final row = (response as List).cast<Map<String, dynamic>>().first;
      final path = row['storage_path'] as String;
      final expiresAt = DateTime.parse(row['expires_at'] as String).toUtc();
      final bytes = await Supabase.instance.client.storage.from('chat-media').download(path);
      if (!mounted) return;
      final remaining = expiresAt.difference(DateTime.now().toUtc());
      if (remaining <= Duration.zero) {
        throw StateError('Timed image expired before it could be displayed.');
      }
      Timer? countdown;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          return StatefulBuilder(builder: (context, updateDialog) {
            var seconds = remaining.inSeconds + (remaining.inMilliseconds % 1000 == 0 ? 0 : 1);
            countdown ??= Timer.periodic(const Duration(milliseconds: 200), (timer) {
              final left = expiresAt.difference(DateTime.now().toUtc());
              if (left <= Duration.zero) {
                timer.cancel();
                if (Navigator.of(dialogContext).canPop()) Navigator.of(dialogContext).pop();
              } else {
                updateDialog(() {});
              }
            });
            seconds = expiresAt.difference(DateTime.now().toUtc()).inSeconds +
                (expiresAt.difference(DateTime.now().toUtc()).inMilliseconds % 1000 == 0 ? 0 : 1);
            return PopScope(
              canPop: false,
              child: Dialog.fullscreen(
                backgroundColor: Colors.black,
                child: SafeArea(
                  child: Stack(
                    children: [
                      Center(child: Image.memory(
                        bytes, fit: BoxFit.contain,
                        gaplessPlayback: false,
                        errorBuilder: (_, __, ___) => Text(_t.imageCannotDisplay, style: TextStyle(color: Colors.white)),
                      )),
                      Positioned(
                        top: 12, right: 16,
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(22)),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            child: Text(_t.secondsRemaining('$seconds'),
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 4, left: 4,
                        child: IconButton(
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          icon: const Icon(Icons.close_rounded, color: Colors.white),
                          tooltip: _t.closeImage,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          });
        },
      );
      countdown?.cancel();
    } catch (error) {
      debugPrint('Open timed image failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t.timedImageUnavailable)),
        );
      }
    } finally {
      if (protectionEnabled) {
        try {
          if (Platform.isAndroid) {
            await ScreenProtector.protectDataLeakageOff();
          } else if (Platform.isIOS) {
            await ScreenProtector.protectDataLeakageWithBlurOff();
          }
          await ScreenProtector.preventScreenshotOff();
        } catch (error) {
          debugPrint('Disable screen protection failed: $error');
        }
      }
    }
  }

  Widget _attachmentPreview(Map<String, dynamic> attachment) {
    final url = attachment['signed_url'] as String?;
    final mime = attachment['mime_type'] as String? ?? '';
    if (attachment['is_view_once'] == true) {
      return Container(
        width: 230, padding: const EdgeInsets.all(14),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        ),
        child: Row(children: [
          const Icon(Icons.timer_rounded, size: 28),
          const SizedBox(width: 10),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_t.timedImage, style: TextStyle(fontWeight: FontWeight.w800)),
              SizedBox(height: 3),
              Text(_t.viewOnce10Seconds, style: TextStyle(fontSize: 10)),
            ],
          )),
          if (attachment['uploader_id'] == Supabase.instance.client.auth.currentUser?.id)
            const Icon(Icons.lock_outline_rounded)
          else if (attachment['viewed_by_me'] == true)
            Tooltip(message: _t.alreadyViewed, child: Icon(Icons.check_circle_outline_rounded))
          else
            IconButton(
              tooltip: _t.viewImage,
              onPressed: () => _openTimedImage(attachment),
              icon: const Icon(Icons.visibility_rounded),
            ),
        ]),
      );
    }
    if (mime.startsWith('audio/')) {
      if (url == null) return Padding(padding: const EdgeInsets.all(8), child: Text(_t.mediaUnavailable));
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: VoiceMessagePlayer(
          url: url,
          durationMs: attachment['duration_ms'] as int?,
        ),
      );
    }
    if (url == null) return Padding(padding: EdgeInsets.all(8), child: Text(_t.mediaUnavailable));
    if (mime.startsWith('image/')) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            children: [
              Image.network(url, width: 230, height: 190, fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox(width: 230, height: 90, child: Center(child: Icon(Icons.broken_image_outlined)))),
              Positioned(
                top: 8,
                right: 8,
                child: Material(
                  color: Colors.black.withValues(alpha: .62),
                  shape: const CircleBorder(),
                  child: IconButton(
                    tooltip: _t.downloadImage,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                    padding: EdgeInsets.zero,
                    onPressed: () => _downloadImageAttachment(attachment),
                    icon: const Icon(Icons.download_rounded, color: Colors.white, size: 21),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (mime.startsWith('video/')) return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Stack(
        children: [
          _VideoMessagePreview(url: url),
          Positioned(
            top: 8,
            right: 8,
            child: Material(
              color: Colors.black.withValues(alpha: .62),
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: _t.downloadVideo,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                padding: EdgeInsets.zero,
                onPressed: () => _downloadVideoAttachment(attachment),
                icon: const Icon(Icons.download_rounded, color: Colors.white, size: 21),
              ),
            ),
          ),
        ],
      ),
    );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.attach_file_rounded), const SizedBox(width: 6),
      Flexible(child: Text(attachment['file_name'] as String? ?? _t.file)),
      const SizedBox(width: 6),
      IconButton(
        tooltip: _t.downloadFile,
        visualDensity: VisualDensity.compact,
        onPressed: () => _downloadFileAttachment(attachment),
        icon: const Icon(Icons.download_rounded),
      ),
    ]);
  }

  Widget _reactionSummary(Map<String, dynamic> message) {
    final reactions = (message['reactions'] as List? ?? []).cast<Map<String, dynamic>>();
    final counts = <String, int>{};
    final mine = <String>{};
    for (final reaction in reactions) {
      final emoji = reaction['emoji'] as String? ?? '';
      if (emoji.isEmpty) continue;
      counts[emoji] = (counts[emoji] ?? 0) + 1;
      if (reaction['user_id'] == _myId) mine.add(emoji);
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 5,
        runSpacing: 5,
        children: counts.entries.map((entry) {
          final selected = mine.contains(entry.key);
          return Material(
            color: selected
                ? _chatAccent.withValues(alpha: .16)
                : Theme.of(context).colorScheme.surface.withValues(alpha: .72),
            borderRadius: BorderRadius.circular(18),
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () async {
                await MessagingService.toggleReaction(message['id'] as String, entry.key);
                await _refresh();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: selected ? _chatAccent.withValues(alpha: .65) : Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .6),
                  ),
                ),
                child: Text(
                  '${entry.key}  ${entry.value}',
                  style: TextStyle(fontSize: 12, fontWeight: selected ? FontWeight.w800 : FontWeight.w500),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  void _toggleMessageSelection(Map<String, dynamic> message) {
    final id = message['id'] as String?;
    if (id == null || message['deleted_at'] != null) return;
    setState(() {
      if (!_selectedMessageIds.add(id)) _selectedMessageIds.remove(id);
    });
  }

  void _clearMessageSelection() {
    if (_selectedMessageIds.isEmpty) return;
    setState(_selectedMessageIds.clear);
  }

  Future<void> _bulkDeleteSelected() async {
    final selected = _messages.where((m) => _selectedMessageIds.contains(m['id'])).toList();
    final permitted = selected.where((m) {
      final mine = m['sender_id'] == _myId;
      return _conversationKind == 'direct' || mine ||
          _myConversationRole == 'owner' || _myConversationRole == 'admin';
    }).toList();
    if (permitted.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف پیام‌های انتخاب‌شده'),
        content: Text('آیا از حذف ' + permitted.length.toString() + ' پیام برای همه مطمئن هستید؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(_t.cancel)),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(_t.delete)),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ids = permitted.map((m) => m['id'] as String).toList();
    _clearMessageSelection();
    var deleted = 0;
    for (final id in ids) {
      try { await MessagingService.deleteMessage(id); deleted++; } catch (_) {}
    }
    await _refresh();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(deleted.toString() + ' از ' + ids.length.toString() + ' پیام حذف شد.')),
    );
  }

  Future<void> _bulkForwardSelected() async {
    final selected = _messages.where((m) => _selectedMessageIds.contains(m['id']) &&
        m['deleted_at'] == null && m['message_type'] == 'text').toList()
      ..sort((a, b) => (a['created_at'] as String).compareTo(b['created_at'] as String));
    if (selected.isEmpty) return;
    final conversations = await MessagingService.loadInbox();
    if (!mounted) return;
    final targets = conversations.where((item) => item.id != widget.conversationId).toList();
    final targetId = await showModalBottomSheet<String>(
      context: context, showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * .6,
        child: targets.isEmpty
          ? const Center(child: Text('گفتگوی دیگری برای فوروارد وجود ندارد.'))
          : ListView.builder(
              itemCount: targets.length,
              itemBuilder: (context, index) {
                final target = targets[index];
                return ListTile(
                  leading: Icon(target.kind == 'group' ? Icons.groups_outlined :
                    target.kind == 'channel' ? Icons.campaign_outlined : Icons.person_outline),
                  title: Text(target.title),
                  onTap: () => Navigator.pop(sheetContext, target.id),
                );
              },
            ),
      )),
    );
    if (targetId == null || !mounted) return;
    final ids = selected.map((m) => m['id'] as String).toList();
    _clearMessageSelection();
    var forwarded = 0;
    for (final id in ids) {
      try { await MessagingService.forwardTextMessage(id, targetId); forwarded++; } catch (_) {}
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(forwarded.toString() + ' از ' + ids.length.toString() + ' پیام فوروارد شد.')),
    );
  }

  Future<void> _messageActions(Map<String, dynamic> message) async {
    if (message['deleted_at'] != null) return;
    final mine = message['sender_id'] == _myId;
    final createdAt = DateTime.tryParse(message['created_at'] as String? ?? '');
    final canEdit = mine && createdAt != null &&
        DateTime.now().difference(createdAt) <= const Duration(hours: 2);
    final canModerate = _conversationKind == 'direct' ||
        mine || _myConversationRole == 'owner' || _myConversationRole == 'admin';
    final canPin = _conversationKind == 'direct' ||
        _myConversationRole == 'owner' || _myConversationRole == 'admin';
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(message['is_starred'] == true ? Icons.star_rounded : Icons.star_border_rounded),
              title: Text(message['is_starred'] == true ? _t.starredRemove : _t.starMessage),
              onTap: () => Navigator.pop(context, 'star'),
            ),
            if (canPin) ListTile(
              leading: Icon(message['is_pinned'] == true ? Icons.push_pin_rounded : Icons.push_pin_outlined),
              title: Text(message['is_pinned'] == true ? _t.unpinMessage : _t.pinMessage),
              onTap: () => Navigator.pop(context, 'pin'),
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: Text(_t.copyMessageText),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
            if (message['message_type'] == 'text')
              ListTile(
                leading: const Icon(Icons.forward_rounded),
                title: Text(_t.forwardToConversation),
                onTap: () => Navigator.pop(context, 'forward'),
              ),
            ListTile(
              leading: const Icon(Icons.reply_rounded),
              title: Text(_t.replyToMessage),
              onTap: () => Navigator.pop(context, 'reply'),
            ),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              children: ['👍', '❤️', '😂', '😮', '😢', '🔥'].map((emoji) =>
                TextButton(
                  onPressed: () => Navigator.pop(context, 'reaction:$emoji'),
                  child: Text(emoji, style: const TextStyle(fontSize: 24)),
                ),
              ).toList(),
            ),
            if (canEdit) ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(_t.editMessage),
              onTap: () => Navigator.pop(context, 'edit'),
            ),
            if (canModerate) ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Colors.red),
              title: Text(_t.deleteForEveryone, style: TextStyle(color: Colors.red)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
            if (!mine) ListTile(
              leading: const Icon(Icons.flag_outlined, color: Colors.orange),
              title: Text(_t.reportThisMessage),
              subtitle: Text(_t.privateAdminReview),
              onTap: () => Navigator.pop(context, 'report'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    try {
      if (action == 'star') {
        await MessagingService.toggleMessageStar(message['id'] as String);
        await _refresh();
      } else if (action == 'pin') {
        if (message['is_pinned'] == true) {
          await MessagingService.unpinMessage(message['id'] as String);
        } else {
          await MessagingService.pinMessage(message['id'] as String);
        }
        await _refresh();
      } else if (action == 'copy') {
        await Clipboard.setData(ClipboardData(text: message['body'] as String? ?? ''));
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t.messageTextCopied)));
      } else if (action == 'forward') {
        final conversations = await MessagingService.loadInbox();
        final targets = conversations.where((item) => item.id != widget.conversationId).toList();
        final targetId = await showModalBottomSheet<String>(
          context: context, showDragHandle: true,
          builder: (sheetContext) => SafeArea(child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * .6,
            child: targets.isEmpty
              ? Center(child: Text(_t.noOtherConversationsToForward))
              : ListView.builder(
                  itemCount: targets.length,
                  itemBuilder: (context, index) {
                    final target = targets[index];
                    return ListTile(
                      leading: Icon(target.kind == 'group' ? Icons.groups_outlined :
                        target.kind == 'channel' ? Icons.campaign_outlined : Icons.person_outline),
                      title: Text(target.title),
                      onTap: () => Navigator.pop(sheetContext, target.id),
                    );
                  },
                ),
          )),
        );
        if (targetId != null) {
          await MessagingService.forwardTextMessage(message['id'] as String, targetId);
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_t.messageForwarded)));
        }
      } else if (action == 'reply') {
        setState(() {
          _replyToId = message['id'] as String;
          _replyToBody = message['body'] as String? ?? '';
        });
      } else if (action.startsWith('reaction:')) {
        await MessagingService.toggleReaction(message['id'] as String, action.substring(9));
        await _refresh();
      } else if (action == 'edit') {
        final controller = TextEditingController(text: message['body'] as String? ?? '');
        final updated = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(_t.editMessage),
            content: TextField(controller: controller, autofocus: true, maxLines: 5, maxLength: 10000),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(_t.cancel)),
              FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(_t.save)),
            ],
          ),
        );
        controller.dispose();
        if (updated != null) {
          await MessagingService.editMessage(message['id'] as String, updated);
          await _refresh();
        }
      } else if (action == 'report') {
        final reason = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          builder: (sheetContext) => SafeArea(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(padding: EdgeInsets.all(16),
                child: Text(_t.messageReportReason, style: TextStyle(fontWeight: FontWeight.w900))),
              for (final item in [
                ('spam',_t.spamOrAds),
                ('harassment',_t.harassment),
                ('threat',_t.threatOrDangerousContent),
                ('privacy',_t.privacyViolation),
                ('inappropriate',_t.inappropriateContent),
                ('other',_t.other),
              ])
                ListTile(title: Text(item.$2), onTap: () => Navigator.pop(sheetContext, item.$1)),
            ],
          )),
        );
        if (reason != null) {
          final detailsController = TextEditingController();
          final details = await showDialog<String>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(_t.additionalDetails),
              content: TextField(controller: detailsController, maxLength: 1000,
                minLines: 2, maxLines: 5, decoration: InputDecoration(
                  hintText: _t.optionalShortExplanation)),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialogContext, ''), child: Text(_t.skip)),
                FilledButton(onPressed: () => Navigator.pop(dialogContext, detailsController.text.trim()),
                  child: Text(_t.submitReport)),
              ],
            ),
          );
          detailsController.dispose();
          if (details != null) {
            await Supabase.instance.client.rpc('report_message', params: {
              'p_message_id': message['id'],
              'p_reason': reason,
              'p_details': details.isEmpty ? null : details,
            });
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(_t.reportSubmitted)));
          }
        }
      } else if (action == 'delete') {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(_t.deleteMessage),
            content: Text(_t.deleteMessageForEveryoneConfirm),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(_t.cancel)),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(_t.delete)),
            ],
          ),
        );
        if (confirmed == true) {
          await MessagingService.deleteMessage(message['id'] as String);
          await _refresh();
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t.actionFailedRetry)),
        );
      }
    }
  }

  Future<void> _showPinnedMessages(List<Map<String, dynamic>> pinned) async {
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * .55,
        child: ListView.separated(
          itemCount: pinned.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final message = pinned[index];
            return ListTile(
              leading: const Icon(Icons.push_pin_rounded),
              title: Text(message['body'] as String? ?? _t.mediaMessage,
                maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(_time(message['created_at'] as String?)),
            );
          },
        ),
      )),
    );
  }

  Future<void> _showStarredMessages() async {
    try {
      final rows = await MessagingService.loadStarredMessages(widget.conversationId);
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context, isScrollControlled: true, showDragHandle: true,
        builder: (sheetContext) => SafeArea(child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .65,
          child: rows.isEmpty ? Center(child: Text(_t.noStarredMessagesYet))
            : ListView.separated(
                itemCount: rows.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final message = rows[index]['messages'] as Map<String, dynamic>;
                  return ListTile(
                    leading: const Icon(Icons.star_rounded, color: Colors.amber),
                    title: Text(message['body'] as String? ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text(_time(message['created_at'] as String?)),
                  );
                },
              ),
        )),
      );
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.starredMessagesLoadFailed)));
    }
  }

  String _messageDate(String? value) {
    final date = value == null ? null : DateTime.tryParse(value)?.toLocal();
    return date == null ? '' : persianDate(date);
  }

  String _time(String? value) {
    if (value == null) return '';
    final date = DateTime.tryParse(value)?.toLocal();
    if (date == null) return '';
    return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.kind});
  final String kind;

  @override
  Widget build(BuildContext context) {
    final _t = AppLocalizations.of(context)!;
    final isChannel = kind == 'channel';
    final isGroup = kind == 'group';
    final title = isChannel
        ? _t.channelNoPostsYet
        : isGroup ? _t.groupNoMessagesYet : _t.startConversation;
    final subtitle = isChannel
        ? _t.channelFirstPostHint
        : isGroup ? _t.groupFirstMessageHint : _t.conversationFirstMessageHint;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(isChannel ? Icons.campaign_outlined : isGroup ? Icons.groups_outlined : Icons.forum_outlined,
                size: 48, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
            const SizedBox(height: 6),
            Text(subtitle, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

class _VideoMessagePreview extends StatefulWidget {
  const _VideoMessagePreview({required this.url});
  final String url;
  @override
  State<_VideoMessagePreview> createState() => _VideoMessagePreviewState();
}

class _VideoMessagePreviewState extends State<_VideoMessagePreview> {
  late final VideoPlayerController _controller;
  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.networkUrl(Uri.parse(widget.url))
      ..initialize().then((_) { if (mounted) setState(() {}); });
  }
  @override
  void dispose() { _controller.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    if (!_controller.value.isInitialized) {
      return const SizedBox(width: 230, height: 130, child: Center(child: CircularProgressIndicator()));
    }
    return GestureDetector(
      onTap: () {
        if (_controller.value.isPlaying) { _controller.pause(); } else { _controller.play(); }
        setState(() {});
      },
      child: SizedBox(width: 230, child: AspectRatio(
        aspectRatio: _controller.value.aspectRatio,
        child: Stack(alignment: Alignment.center, children: [
          VideoPlayer(_controller),
          if (!_controller.value.isPlaying)
            const CircleAvatar(backgroundColor: Colors.black54, child: Icon(Icons.play_arrow_rounded, color: Colors.white)),
        ]),
      )),
    );
  }
}
