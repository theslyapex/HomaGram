import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_player/video_player.dart';

import '../../messaging/data/messaging_service.dart';
import '../data/reel_watch_service.dart';

class ReelWatchPartyScreen extends StatefulWidget {
  const ReelWatchPartyScreen({
    required this.sessionId,
    required this.conversationId,
    super.key,
  });

  final String sessionId;
  final String conversationId;

  @override
  State<ReelWatchPartyScreen> createState() => _ReelWatchPartyScreenState();
}

class _ReelWatchPartyScreenState extends State<ReelWatchPartyScreen>
    with WidgetsBindingObserver {
  final _client = Supabase.instance.client;
  PageController _pageController = PageController();
  List<Map<String, dynamic>> _reels = [];
  ReelWatchSession? _session;
  RealtimeChannel? _channel;
  VideoPlayerController? _video;
  int _index = 0;
  bool _loading = true;
  bool _busy = false;
  bool _applyingRemote = false;
  bool _liked = false;
  bool _sessionEnded = false;
  bool _hasMore = true;
  bool _loadingMore = false;
  String? _lastCreatedAt;
  Timer? _positionTimer;
  String? _error;
  String? _videoError;
  int _lastSequence = -1;
  Map<String, dynamic>? get _current =>
      _reels.isEmpty || _index >= _reels.length ? null : _reels[_index];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  Future<void> _load() async {
    try {
      final session = await ReelWatchService.loadSession(widget.sessionId);
      if (session == null || session.status != 'active') {
        throw StateError('این نشست دیگر فعال نیست.');
      }
      final rows = await _client.from('posts')
          .select('id,author_id,author_username,author_display_name,caption,media_path,media_type,cover_path,created_at,is_public,is_reel')
          .eq('is_reel', true)
          .eq('is_public', true)
          .order('created_at', ascending: false)
          .limit(60);
      final reels = await _hydrateRows(rows);
      _lastCreatedAt = rows.isEmpty ? null : rows.last['created_at']?.toString();
      _hasMore = rows.length == 60;
      if (!mounted) return;
      if (reels.isEmpty) throw StateError('فعلاً ریلز قابل پخشی پیدا نشد.');
      var startIndex = session.currentPostId == null
          ? 0
          : reels.indexWhere((r) => r['id'] == session.currentPostId);
      if (startIndex < 0) startIndex = 0;
      _pageController.dispose();
      _pageController = PageController(initialPage: startIndex);
      setState(() {
        _session = session;
        _reels = reels;
        _index = startIndex;
        _lastSequence = session.eventSequence;
        _loading = false;
      });
      await _initializeVideo();
      await _refreshSharedLike();
      _channel = ReelWatchService.watchSession(
        sessionId: widget.sessionId,
        onSnapshot: _applySnapshot,
        onEvent: _applyEvent,
      );
      if (session.currentPostId == null) {
        await _sendState('next', postId: reels.first['id'] as String);
      } else {
        await _syncPlayback(session);
      }
    } catch (error) {
      if (mounted) setState(() {
        _error = error.toString().replaceFirst('Bad state: ', '');
        _loading = false;
      });
    }
  }

  Future<List<Map<String, dynamic>>> _hydrateRows(List<dynamic> rows) async {
    final output = <Map<String, dynamic>>[];
    for (final row in rows) {
      final item = Map<String, dynamic>.from(row);
      final path = item['media_path'] as String?;
      if (path == null || path.isEmpty) continue;
      try {
        item['media_url'] = await _client.storage.from('post-media')
            .createSignedUrl(path, 3600);
        output.add(item);
      } catch (_) {}
    }
    return output;
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _reels.isEmpty) return;
    final cursor = _lastCreatedAt;
    if (cursor == null) {
      if (mounted) setState(() => _hasMore = false);
      return;
    }
    _loadingMore = true;
    try {
      final rows = await _client.from('posts')
          .select('id,author_id,author_username,author_display_name,caption,media_path,media_type,cover_path,created_at,is_public,is_reel')
          .eq('is_reel', true)
          .eq('is_public', true)
          .lt('created_at', cursor)
          .order('created_at', ascending: false)
          .limit(60);
      final next = await _hydrateRows(rows);
      if (!mounted) return;
      setState(() {
        _reels = [..._reels, ...next];
        _lastCreatedAt = rows.isEmpty ? _lastCreatedAt : rows.last['created_at']?.toString();
        _hasMore = rows.length == 60;
      });
    } catch (error) {
      if (mounted) _snack('دریافت ریلزهای بعدی ناموفق بود: $error');
    } finally {
      _loadingMore = false;
    }
  }

  Future<void> _loadMoreUntilPost(String postId) async {
    while (mounted && _hasMore && !_reels.any((reel) => reel['id'] == postId)) {
      final beforeCursor = _lastCreatedAt;
      await _loadMore();
      if (_lastCreatedAt == beforeCursor) break;
    }
  }

  Future<void> _initializeVideo() async {
    final reel = _current;
    if (reel == null) return;
    final old = _video;
    _video = null;
    if (old != null) await old.dispose();
    String? url = reel['media_url'] as String?;
    try {
      final path = reel['media_path'] as String?;
      if (path != null && path.isNotEmpty) {
        // Refresh signed URLs on every player initialization so expired links
        // do not strand an otherwise healthy watch session.
        url = await _client.storage.from('post-media').createSignedUrl(path, 3600);
        reel['media_url'] = url;
      }
    } catch (_) {}
    if (url == null || url.isEmpty) {
      if (mounted) setState(() => _videoError = 'دریافت نشانی پخش این ریلز ممکن نشد.');
      return;
    }
    final controller = VideoPlayerController.networkUrl(Uri.parse(url));
    _video = controller;
    try {
      await controller.initialize().timeout(const Duration(seconds: 25));
      await controller.setLooping(true);
      if (mounted && identical(_video, controller)) {
        setState(() => _videoError = null);
      }
      final session = _session;
      if (session != null) await _syncPlayback(session);
    } catch (_) {
      await controller.dispose();
      if (identical(_video, controller)) _video = null;
      if (mounted) setState(() => _videoError = 'پخش این ریلز ممکن نشد. برای دریافت دوباره و تلاش مجدد بزنید.');
    }
  }

  Future<void> _applySnapshot(Map<String, dynamic> row) async {
    if (!mounted) return;
    final session = ReelWatchSession.fromMap(row);
    if (session.eventSequence <= _lastSequence && session.status == 'active') return;
    _lastSequence = session.eventSequence;
    if (session.status != 'active') {
      setState(() {
        _session = session;
        _sessionEnded = true;
      });
      await _video?.pause();
      return;
    }
    if (session.currentPostId != null &&
        !_reels.any((r) => r['id'] == session.currentPostId)) {
      await _loadMoreUntilPost(session.currentPostId!);
    }
    final targetIndex = session.currentPostId == null
        ? _index
        : _reels.indexWhere((r) => r['id'] == session.currentPostId);
    final changedReel = targetIndex >= 0 && targetIndex != _index;
    setState(() => _session = session);
    if (changedReel) {
      _applyingRemote = true;
      setState(() {
        _index = targetIndex;
        _liked = false;
      });
      if (_pageController.hasClients) {
        await _pageController.animateToPage(
          targetIndex,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
      await _initializeVideo();
      await _refreshSharedLike();
      _applyingRemote = false;
    }
    await _syncPlayback(session);
  }

  void _applyEvent(Map<String, dynamic> event) {
    final sequence = (event['event_sequence'] as num?)?.toInt() ?? 0;
    final type = event['event_type'];
    final actor = event['actor_id'];
    if (type == 'reaction' && actor != _client.auth.currentUser?.id) {
      final emoji = (event['payload'] as Map?)?['emoji']?.toString() ?? '✨';
      if (mounted) _snack('همراه شما واکنش نشان داد $emoji');
    } else if (type == 'watch_comment' && actor != _client.auth.currentUser?.id) {
      if (mounted) _snack('همراه شما برای این ریلز نظر گذاشت.');
    } else if (type == 'shared_like' &&
        event['post_id'] == _current?['id'] &&
        actor != _client.auth.currentUser?.id && mounted) {
      setState(() => _liked = true);
      _snack('همراه شما این ریلز را لایک مشترک کرد.');
    }
    if (sequence <= _lastSequence) return;
    if (sequence > _lastSequence + 1) unawaited(_reloadSnapshot());
  }

  Future<void> _reloadSnapshot() async {
    final fresh = await ReelWatchService.loadSession(widget.sessionId);
    if (fresh != null && mounted) await _applySnapshot({
      'id': fresh.id,
      'conversation_id': fresh.conversationId,
      'invited_by': fresh.invitedBy,
      'invited_user_id': fresh.invitedUserId,
      'status': fresh.status,
      'event_sequence': fresh.eventSequence,
      'playback_position_ms': fresh.playbackPositionMs,
      'is_playing': fresh.isPlaying,
      'current_post_id': fresh.currentPostId,
      'created_at': fresh.createdAt.toUtc().toIso8601String(),
      'started_at': fresh.startedAt?.toUtc().toIso8601String(),
      'ended_at': fresh.endedAt?.toUtc().toIso8601String(),
      'expires_at': fresh.expiresAt?.toUtc().toIso8601String(),
    });
  }

  Future<void> _syncPlayback(ReelWatchSession session) async {
    final controller = _video;
    if (controller == null || !controller.value.isInitialized) return;
    final target = Duration(milliseconds: session.playbackPositionMs);
    final drift = (controller.value.position - target).inMilliseconds.abs();
    if (drift > 1200) await controller.seekTo(target);
    if (session.isPlaying && !controller.value.isPlaying) {
      await controller.play();
    } else if (!session.isPlaying && controller.value.isPlaying) {
      await controller.pause();
    }
    if (session.isPlaying) {
      _startPositionSync();
    } else {
      _positionTimer?.cancel();
      _positionTimer = null;
    }
  }

  Future<void> _sendState(String action, {String? postId, int positionMs = 0}) async {
    if (_busy || _sessionEnded) return;
    setState(() => _busy = true);
    try {
      final sequence = await ReelWatchService.setPlaybackState(
        sessionId: widget.sessionId,
        action: action,
        postId: postId,
        positionMs: positionMs,
      );
      if (sequence < 0) {
        await _reloadSnapshot();
      } else {
        _lastSequence = sequence > _lastSequence ? sequence : _lastSequence;
        final previousSession = _session;
        if (previousSession != null) {
          final nextPosition = action == 'next' || action == 'previous'
              ? 0
              : positionMs;
          setState(() {
            _session = ReelWatchSession(
              id: previousSession.id,
              conversationId: previousSession.conversationId,
              invitedBy: previousSession.invitedBy,
              invitedUserId: previousSession.invitedUserId,
              status: previousSession.status,
              eventSequence: sequence,
              playbackPositionMs: nextPosition,
              isPlaying: action == 'play' ? true
                  : action == 'pause' ? false : previousSession.isPlaying,
              currentPostId: postId ?? previousSession.currentPostId,
              createdAt: previousSession.createdAt,
              startedAt: previousSession.startedAt,
              endedAt: previousSession.endedAt,
              expiresAt: previousSession.expiresAt,
            );
          });
        }
        if (postId != null) {
          final target = _reels.indexWhere((r) => r['id'] == postId);
          if (target >= 0 && target != _index) {
            _applyingRemote = true;
            setState(() {
              _index = target;
              _liked = false;
            });
            if (_pageController.hasClients) {
              await _pageController.animateToPage(target,
                duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
            }
            await _initializeVideo();
            await _refreshSharedLike();
            _applyingRemote = false;
          }
        }
        final controller = _video;
        if (controller != null && controller.value.isInitialized) {
          if (action == 'play' && !controller.value.isPlaying) {
            await controller.play();
          } else if (action == 'pause' && controller.value.isPlaying) {
            await controller.pause();
          } else if (action == 'seek') {
            await controller.seekTo(Duration(milliseconds: positionMs));
          } else if (action == 'next' || action == 'previous') {
            await controller.seekTo(Duration.zero);
            if (_session?.isPlaying == true && !controller.value.isPlaying) {
              await controller.play();
            } else if (_session?.isPlaying == false && controller.value.isPlaying) {
              await controller.pause();
            }
          }
        }
        if (action == 'play') {
          _startPositionSync();
        } else if (action == 'pause') {
          _positionTimer?.cancel();
          _positionTimer = null;
        }
      }
    } catch (error) {
      if (mounted) _snack('همگام‌سازی انجام نشد: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onPageChanged(int index) async {
    if (_applyingRemote || index < 0) return;
    if (index >= _reels.length) {
      await _loadMore();
      if (index < _reels.length && mounted) await _onPageChanged(index);
      return;
    }
    if (index == _index) return;
    final direction = index > _index ? 'next' : 'previous';
    setState(() {
      _index = index;
      _liked = false;
    });
    await _initializeVideo();
    await _sendState(direction, postId: _reels[index]['id'] as String);
  }

  void _startPositionSync() {
    _positionTimer?.cancel();
    _positionTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      final controller = _video;
      if (!mounted || _busy || _sessionEnded ||
          controller == null || !controller.value.isInitialized ||
          !controller.value.isPlaying) return;
      unawaited(_sendState('seek',
        positionMs: controller.value.position.inMilliseconds));
    });
  }

  Future<void> _navigate(int direction) async {
    final next = (_index + direction).clamp(0, _reels.length - 1).toInt();
    if (next == _index) return;
    await _sendState(
      direction > 0 ? 'next' : 'previous',
      postId: _reels[next]['id'] as String,
    );
  }

  Future<void> _togglePlayback() async {
    final controller = _video;
    if (controller == null || !controller.value.isInitialized) return;
    final playing = controller.value.isPlaying;
    await _sendState(playing ? 'pause' : 'play',
      positionMs: controller.value.position.inMilliseconds);
  }

  Future<void> _refreshSharedLike() async {
    final reel = _current;
    if (reel == null) return;
    try {
      final row = await _client.from('reel_watch_shared_likes')
          .select('post_id')
          .eq('session_id', widget.sessionId)
          .eq('post_id', reel['id'] as String)
          .maybeSingle();
      if (mounted) setState(() => _liked = row != null);
    } catch (_) {}
  }

  Future<void> _sendReaction(String emoji) async {
    if (_sessionEnded) return;
    try {
      await ReelWatchService.sendReaction(
        sessionId: widget.sessionId,
        emoji: emoji,
      );
      if (mounted) _snack('واکنش $emoji ارسال شد.');
    } catch (error) {
      if (mounted) _snack('ارسال واکنش ناموفق بود: $error');
    }
  }

  Future<void> _likeTogether() async {
    final reel = _current;
    if (reel == null || _liked) return;
    try {
      final created = await ReelWatchService.createSharedLike(
        sessionId: widget.sessionId,
        postId: reel['id'] as String,
      );
      if (mounted) setState(() => _liked = true);
      if (created && mounted) _snack('این ریلز برای هر دوی شما لایک شد.');
    } catch (error) {
      if (mounted) _snack('ثبت لایک مشترک ناموفق بود: $error');
    }
  }

  Future<void> _openComments() async {
    final reel = _current;
    if (reel == null) return;
    final wasPlaying = _video?.value.isPlaying == true;
    if (wasPlaying) await _sendState('pause',
      positionMs: _video!.value.position.inMilliseconds);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (_) => _WatchCommentsSheet(
        sessionId: widget.sessionId,
        postId: reel['id'] as String,
      ),
    );
    if (wasPlaying && mounted && !_sessionEnded) await _sendState('play',
      positionMs: _video?.value.position.inMilliseconds ?? 0);
  }

  Future<void> _openChat() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (_) => _WatchChatSheet(conversationId: widget.conversationId),
    );
  }

  Future<void> _showHistory() async {
    try {
      final history = await ReelWatchService.loadHistory(widget.sessionId);
      if (!mounted) return;
      final ids = history.map((row) => row['post_id'] as String).toList();
      final posts = ids.isEmpty ? <dynamic>[] : await _client.from('posts')
          .select('id,author_username,caption')
          .inFilter('id', ids);
      final byId = {for (final row in posts) row['id'] as String: row};
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheetContext) => SizedBox(
          height: MediaQuery.of(sheetContext).size.height * .6,
          child: Column(children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('تاریخچه تماشای مشترک',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
            ),
            Expanded(child: history.isEmpty
              ? const Center(child: Text('هنوز ریلزی تماشا نشده است.'))
              : ListView.builder(
                  itemCount: history.length,
                  itemBuilder: (context, index) {
                    final row = history[index];
                    final post = byId[row['post_id']];
                    return ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.play_arrow_rounded)),
                      title: Text(post?['author_username'] == null
                        ? 'ریلز حذف‌شده یا در دسترس نیست'
                        : '@${post['author_username']}'),
                      subtitle: Text(post?['caption'] as String? ?? ''),
                    );
                  },
                )),
          ]),
        ),
      );
    } catch (error) {
      if (mounted) _snack('دریافت تاریخچه ناموفق بود: $error');
    }
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _positionTimer?.cancel();
      unawaited(_video?.pause());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _positionTimer?.cancel();
    if (_channel != null) unawaited(ReelWatchService.removeChannel(_channel!));
    _video?.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('تماشای دونفره')),
        body: Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: _load, child: const Text('تلاش دوباره')),
          ]),
        )),
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        PageView.builder(
          controller: _pageController,
          scrollDirection: Axis.vertical,
          itemCount: _reels.length + (_hasMore ? 1 : 0),
          onPageChanged: _onPageChanged,
          itemBuilder: (context, index) {
            if (index >= _reels.length) {
              return const Center(child: CircularProgressIndicator(color: Colors.white));
            }
            final reel = _reels[index];
            final active = index == _index;
            return Stack(fit: StackFit.expand, children: [
              if (active && _videoError != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.cloud_off_rounded, color: Colors.white70, size: 42),
                        const SizedBox(height: 12),
                        Text(_videoError!, textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white)),
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          onPressed: _busy ? null : () async {
                            setState(() { _videoError = null; _busy = true; });
                            try {
                              await _initializeVideo();
                            } finally {
                              if (mounted) setState(() => _busy = false);
                            }
                          },
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('تلاش مجدد برای پخش'),
                        ),
                      ],
                    ),
                  ),
                )
              else if (active && _video?.value.isInitialized == true)
                FittedBox(
                  fit: BoxFit.contain,
                  child: SizedBox(
                    width: _video!.value.size.width,
                    height: _video!.value.size.height,
                    child: VideoPlayer(_video!),
                  ),
                )
              else
                const Center(child: CircularProgressIndicator(color: Colors.white)),
              Positioned(
                left: 18, right: 76, bottom: 42,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('@${reel['author_username'] ?? ''}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Text(reel['caption'] as String? ?? '',
                    maxLines: 3, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, height: 1.5)),
                ]),
              ),
            ]);
          },
        ),
        SafeArea(
          child: Column(children: [
            Row(children: [
              IconButton(onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white)),
              const Expanded(child: Text('تماشای دونفره',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
              IconButton(onPressed: _openChat,
                tooltip: 'گفت‌وگو', icon: const Icon(Icons.chat_bubble_outline, color: Colors.white)),
              IconButton(onPressed: _openComments,
                tooltip: 'نظرات ریلز', icon: const Icon(Icons.mode_comment_outlined, color: Colors.white)),
              IconButton(onPressed: _showHistory,
                tooltip: 'تاریخچه', icon: const Icon(Icons.history_rounded, color: Colors.white)),
              IconButton(onPressed: () async {
                await ReelWatchService.leaveSession(widget.sessionId);
                if (mounted) Navigator.pop(context);
              }, tooltip: 'پایان تماشا',
                icon: const Icon(Icons.close_rounded, color: Colors.white)),
            ]),
            const Spacer(),
            if (_sessionEnded)
              const Text('این نشست به پایان رسیده است.',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            Padding(
              padding: const EdgeInsets.only(right: 12, bottom: 90),
              child: Align(
                alignment: Alignment.centerRight,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(onPressed: _likeTogether,
                    icon: Icon(_liked ? Icons.favorite : Icons.favorite_border,
                      color: _liked ? Colors.redAccent : Colors.white, size: 32)),
                  const Text('لایک مشترک', style: TextStyle(color: Colors.white, fontSize: 10)),
                  const SizedBox(height: 8),
                  for (final emoji in const ['❤️', '😂', '🔥', '😮', '👏'])
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _sendReaction(emoji),
                      icon: Text(emoji, style: const TextStyle(fontSize: 21)),
                    ),
                  const SizedBox(height: 8),
                  IconButton(onPressed: _togglePlayback,
                    icon: Icon(_video?.value.isPlaying == true
                      ? Icons.pause_circle_outline : Icons.play_circle_outline,
                      color: Colors.white, size: 34)),
                  const SizedBox(height: 10),
                  IconButton(onPressed: () => _navigate(1),
                    icon: const Icon(Icons.keyboard_arrow_down_rounded,
                      color: Colors.white, size: 34)),
                ]),
              ),
            ),
          ]),
        ),
        if (_busy)
          const Positioned(top: 58, right: 16,
            child: SizedBox(width: 18, height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))),
        Positioned(
          left: 14, bottom: 14,
          child: DecoratedBox(
            decoration: BoxDecoration(color: colors.surface.withValues(alpha: .8),
              borderRadius: BorderRadius.circular(20)),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text('کنترل پخش برای هر دو نفر فعال است',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ]),
    );
  }
}

class _WatchChatSheet extends StatefulWidget {
  const _WatchChatSheet({required this.conversationId});
  final String conversationId;

  @override
  State<_WatchChatSheet> createState() => _WatchChatSheetState();
}

class _WatchChatSheetState extends State<_WatchChatSheet> {
  final _controller = TextEditingController();
  bool _sending = false;
  int _refreshKey = 0;
  RealtimeChannel? _messagesChannel;

  @override
  void initState() {
    super.initState();
    _messagesChannel = Supabase.instance.client
        .channel('watch-chat-${widget.conversationId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'conversation_id',
            value: widget.conversationId,
          ),
          callback: (_) {
            if (mounted) setState(() => _refreshKey++);
          },
        )
        .subscribe();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    final rows = await Supabase.instance.client.from('messages')
        .select('id,sender_id,body,created_at,deleted_at')
        .eq('conversation_id', widget.conversationId)
        .isFilter('deleted_at', null)
        .order('created_at', ascending: false)
        .limit(40);
    return rows.map((r) => Map<String, dynamic>.from(r)).toList().reversed.toList();
  }

  Future<void> _send() async {
    final body = _controller.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await MessagingService.sendTextMessage(widget.conversationId, body);
      _controller.clear();
      if (mounted) setState(() => _refreshKey++);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ارسال پیام ناموفق بود: $error')));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    if (_messagesChannel != null) {
      unawaited(Supabase.instance.client.removeChannel(_messagesChannel!));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.of(context).size.height * .72,
    child: Column(children: [
      const Padding(
        padding: EdgeInsets.all(16),
        child: Text('گفت‌وگوی هم‌زمان', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
      ),
      Expanded(child: FutureBuilder<List<Map<String, dynamic>>>(
        key: ValueKey(_refreshKey),
        future: _load(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final messages = snapshot.data!;
          if (messages.isEmpty) return const Center(child: Text('هنوز پیامی وجود ندارد.'));
          final uid = Supabase.instance.client.auth.currentUser?.id;
          return ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            itemCount: messages.length,
            itemBuilder: (context, index) {
              final message = messages[index];
              final mine = message['sender_id'] == uid;
              return Align(
                alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  constraints: const BoxConstraints(maxWidth: 280),
                  decoration: BoxDecoration(
                    color: mine ? Theme.of(context).colorScheme.primaryContainer
                      : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16)),
                  child: Text(message['body'] as String? ?? ''),
                ),
              );
            },
          );
        },
      )),
      SafeArea(top: false, child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Row(children: [
          Expanded(child: TextField(
            controller: _controller,
            minLines: 1, maxLines: 3,
            decoration: const InputDecoration(hintText: 'پیام بنویسید…', border: OutlineInputBorder()),
            onSubmitted: (_) => _send(),
          )),
          const SizedBox(width: 8),
          IconButton.filled(onPressed: _sending ? null : _send,
            icon: const Icon(Icons.send_rounded)),
        ]),
      )),
    ]),
  );
}


class _WatchCommentsSheet extends StatefulWidget {
  const _WatchCommentsSheet({
    required this.sessionId,
    required this.postId,
  });

  final String sessionId;
  final String postId;

  @override
  State<_WatchCommentsSheet> createState() => _WatchCommentsSheetState();
}

class _WatchCommentsSheetState extends State<_WatchCommentsSheet> {
  final _controller = TextEditingController();
  bool _loading = true;
  bool _sending = false;
  List<Map<String, dynamic>> _comments = [];
  RealtimeChannel? _eventsChannel;

  @override
  void initState() {
    super.initState();
    _load();
    _eventsChannel = Supabase.instance.client
        .channel('watch-comments-${widget.sessionId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'reel_watch_session_events',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'session_id',
            value: widget.sessionId,
          ),
          callback: (payload) {
            if (payload.newRecord['event_type'] == 'watch_comment') {
              _load();
            }
          },
        )
        .subscribe();
  }

  Future<void> _load() async {
    try {
      final rows = await Supabase.instance.client.from('post_comments')
          .select('id,user_id,body,created_at,watch_session_id')
          .eq('post_id', widget.postId)
          .order('created_at', ascending: true)
          .limit(100);
      final ids = rows.map((row) => row['user_id'] as String).toSet().toList();
      final profiles = ids.isEmpty ? <dynamic>[] : await Supabase.instance.client
          .from('profiles')
          .select('id,username,display_name')
          .inFilter('id', ids);
      final byId = {
        for (final profile in profiles)
          profile['id'] as String: Map<String, dynamic>.from(profile),
      };
      if (!mounted) return;
      setState(() {
        _comments = rows.map((row) {
          final item = Map<String, dynamic>.from(row);
          item['profile'] = byId[item['user_id']];
          return item;
        }).toList();
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() async {
    final body = _controller.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await ReelWatchService.createComment(
        sessionId: widget.sessionId,
        postId: widget.postId,
        body: body,
      );
      _controller.clear();
      await _load();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ثبت نظر ناموفق بود: $error')),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    if (_eventsChannel != null) {
      unawaited(Supabase.instance.client.removeChannel(_eventsChannel!));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.of(context).size.height * .76,
    child: Column(children: [
      const Padding(
        padding: EdgeInsets.all(16),
        child: Text('نظرات ریلز',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
      ),
      Expanded(child: _loading
        ? const Center(child: CircularProgressIndicator())
        : _comments.isEmpty
          ? const Center(child: Text('هنوز نظری ثبت نشده است.'))
          : ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              itemCount: _comments.length,
              itemBuilder: (context, index) {
                final comment = _comments[index];
                final profile = comment['profile'] as Map<String, dynamic>?;
                final uid = Supabase.instance.client.auth.currentUser?.id;
                final author = comment['user_id'] == uid
                    ? 'شما'
                    : (profile?['display_name'] as String?)?.trim().isNotEmpty == true
                        ? (profile!['display_name'] as String)
                        : '@${profile?['username'] ?? 'کاربر'}';
                final viaSession = comment['watch_session_id'] == widget.sessionId;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text(author,
                          style: const TextStyle(fontWeight: FontWeight.w800))),
                        if (viaSession)
                          const Text('از تماشای دونفره',
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                      ]),
                      const SizedBox(height: 5),
                      Text(comment['body'] as String? ?? ''),
                    ]),
                  ),
                );
              },
            )),
      SafeArea(top: false, child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Row(children: [
          Expanded(child: TextField(
            controller: _controller,
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText: 'نظر خود را بنویسید…',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _send(),
          )),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: _sending ? null : _send,
            icon: const Icon(Icons.send_rounded),
          ),
        ]),
      )),
    ]),
  );
}
