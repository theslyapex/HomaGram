import 'package:homagram/app/presentation/homagram_branding.dart';
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/cache/story_video_cache.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/theme/app_theme.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../auth/data/auth_service.dart';
import 'create_post_screen.dart';
import 'explore_screen.dart';
import '../../../core/widgets/linkified_text.dart';
import 'public_profile_screen.dart';
import 'stories_screen.dart';
import '../../messaging/data/messaging_service.dart';
import '../../messaging/presentation/voice_message_widgets.dart';
import '../../../core/utils/persian_date.dart';

class FeedScreen extends StatefulWidget {
  const FeedScreen({super.key});

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  static const int _pageSize = 10;
  final ScrollController _scrollController = ScrollController();
  final List<Map<String, dynamic>> _items = [];
  String? _myAvatarUrl;
  bool _loadingInitial = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  Object? _loadError;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadMyAvatar();
    _loadFirstPage();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _loadingMore || !_hasMore) return;
    if (_scrollController.position.extentAfter < 900) {
      _loadNextPage();
    }
  }

  Future<void> _loadMyAvatar() async {
    try {
      final client = AuthService.client;
      final uid = client.auth.currentUser?.id;
      if (uid == null) return;
      final profile = await client.from('profiles')
          .select('avatar_path').eq('id', uid).maybeSingle();
      final path = profile?['avatar_path'] as String?;
      if (path == null || path.isEmpty) return;
      final url = await client.storage.from('avatars').createSignedUrl(path, 3600);
      if (mounted) setState(() => _myAvatarUrl = url);
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> _loadPage(int offset) async {
    final client = AuthService.client;
    final rows = await client.from('posts')
        .select('id,author_id,author_username,author_display_name,caption,media_path,media_type,cover_path,created_at')
        .order('created_at', ascending: false)
        .order('id', ascending: false)
        .range(offset, offset + _pageSize - 1);

    final mentionedUsernames = <String>{
      for (final row in rows)
        ...RegExp(r'(?<![a-zA-Z0-9_])@([a-zA-Z0-9_]{3,24})')
            .allMatches(row['caption'] as String? ?? '')
            .map((match) => match.group(1)!.toLowerCase()),
    };
    final mentionedProfiles = mentionedUsernames.isEmpty
        ? <dynamic>[]
        : await client.from('profiles')
            .select('id,username,display_name,avatar_path')
            .inFilter('username', mentionedUsernames.toList());
    final mentionedByUsername = <String, Map<String, dynamic>>{
      for (final profile in mentionedProfiles)
        (profile['username'] as String).toLowerCase(): Map<String, dynamic>.from(profile),
    };
    final authorIds = rows.map((row) => row['author_id'] as String).toSet().toList();
    final profiles = authorIds.isEmpty
        ? <dynamic>[]
        : await client.from('profiles')
            .select('id,avatar_path')
            .inFilter('id', authorIds);
    final profileById = <String, Map<String, dynamic>>{
      for (final profile in profiles)
        profile['id'] as String: Map<String, dynamic>.from(profile),
    };

    // Fetch interaction data once for the whole page, not five times per card.
    final postIds = rows.map((row) => row['id'] as String).toList();
    final uid = client.auth.currentUser?.id;
    if (postIds.isNotEmpty && uid != null) {
      try {
        final interactionResults = await Future.wait([
          client.from('post_likes').select('post_id,user_id').inFilter('post_id', postIds),
          client.from('post_comments').select('post_id').inFilter('post_id', postIds),
          client.from('saved_posts').select('post_id').eq('user_id', uid).inFilter('post_id', postIds),
          client.from('post_reposts').select('post_id').eq('user_id', uid).inFilter('post_id', postIds),
        ]);
        final likesByPost = <String, int>{};
        final commentsByPost = <String, int>{};
        final likedByMe = <String>{};
        final savedByMe = <String>{};
        final repostedByMe = <String>{};
        for (final row in interactionResults[0]) {
          final postId = row['post_id'] as String;
          likesByPost[postId] = (likesByPost[postId] ?? 0) + 1;
          if (row['user_id'] == uid) likedByMe.add(postId);
        }
        for (final row in interactionResults[1]) {
          final postId = row['post_id'] as String;
          commentsByPost[postId] = (commentsByPost[postId] ?? 0) + 1;
        }
        savedByMe.addAll(interactionResults[2].map((row) => row['post_id'] as String));
        repostedByMe.addAll(interactionResults[3].map((row) => row['post_id'] as String));
        for (final row in rows) {
          final postId = row['id'] as String;
          row['_interaction_state_loaded'] = true;
          row['_likes_count'] = likesByPost[postId] ?? 0;
          row['_comments_count'] = commentsByPost[postId] ?? 0;
          row['_liked_by_me'] = likedByMe.contains(postId);
          row['_saved_by_me'] = savedByMe.contains(postId);
          row['_reposted_by_me'] = repostedByMe.contains(postId);
        }
      } catch (_) {
        // Preserve the per-card fallback if the batch query is unavailable.
      }
    }

    // Resolve each post's media URLs concurrently instead of waiting for up to
    // three storage round-trips per post in a serial loop.
    final result = await Future.wait(rows.map((item) async {
      final post = Map<String, dynamic>.from(item);
      final author = profileById[post['author_id'] as String];
      final usernames = RegExp(r'(?<![a-zA-Z0-9_])@([a-zA-Z0-9_]{3,24})')
          .allMatches(post['caption'] as String? ?? '')
          .map((match) => match.group(1)!.toLowerCase()).toSet();
      final taggedProfiles = usernames
          .map((username) => mentionedByUsername[username])
          .whereType<Map<String, dynamic>>()
          .where((profile) => profile['id'] != post['author_id'])
          .toList();
      post['mentioned_profiles'] = taggedProfiles;
      final avatarPath = author?['avatar_path'] as String?;
      final mediaPath = post['media_path'] as String?;
      final coverPath = post['cover_path'] as String?;
      final futures = <Future<void>>[];

      if (avatarPath != null && avatarPath.isNotEmpty) {
        futures.add(client.storage.from('avatars')
            .createSignedUrl(avatarPath, 3600)
            .then<void>((url) { post['author_avatar_url'] = url; })
            .catchError((_) {}));
      }
      for (final tagged in taggedProfiles) {
        final taggedAvatar = tagged['avatar_path'] as String?;
        if (taggedAvatar == null || taggedAvatar.isEmpty) continue;
        futures.add(client.storage.from('avatars')
            .createSignedUrl(taggedAvatar, 900)
            .then<void>((url) { tagged['avatar_url'] = url; })
            .catchError((_) {}));
      }
      if (mediaPath != null && mediaPath.isNotEmpty) {
        futures.add(client.storage.from('post-media')
            .createSignedUrl(mediaPath, 3600)
            .then<void>((url) { post['media_url'] = url; })
            .catchError((_) { post['media_unavailable'] = true; }));
      }
      if (coverPath != null && coverPath.isNotEmpty) {
        futures.add(client.storage.from('post-media')
            .createSignedUrl(coverPath, 3600)
            .then<void>((url) { post['cover_url'] = url; })
            .catchError((_) {}));
      }
      await Future.wait(futures);
      return post;
    }));
    return result;
  }

  Future<void> _loadFirstPage() async {
    if (mounted) setState(() {
      _loadingInitial = true;
      _loadError = null;
      _items.clear();
      _hasMore = true;
    });
    try {
      final page = await _loadPage(0);
      if (!mounted) return;
      setState(() {
        _items.addAll(page);
        _hasMore = page.length == _pageSize;
        _loadingInitial = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error;
        _loadingInitial = false;
      });
    }
  }

  Future<void> _loadNextPage() async {
    if (_loadingInitial || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await _loadPage(_items.length);
      if (!mounted) return;
      setState(() {
        _items.addAll(page);
        _hasMore = page.length == _pageSize;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _refresh() async {
    await _loadFirstPage();
  }

  Future<void> _createPost() async {
    final published = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const CreatePostScreen()),
    );
    if (published == true && mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) => HomaGramEntrance(child: Column(
    children: [
      const StoriesStrip(),
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
        child: InkWell(
          onTap: _createPost,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
            decoration: BoxDecoration(
              color: Theme.of(context).cardTheme.color,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .2)),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: const Color(0x223FD6D0),
                  backgroundImage: _myAvatarUrl == null ? null : NetworkImage(_myAvatarUrl!),
                  child: _myAvatarUrl == null
                      ? const Icon(Icons.person_outline, color: HomaGramTheme.turquoise)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(_t.feedComposerHint,
                    style: const TextStyle(color: Color(0xFF8490A4)))),
                HomaGramSpringPress(child: IconButton(
                  tooltip: _t.feedCreatePost,
                  onPressed: _createPost,
                  icon: const Icon(Icons.add_circle_rounded,
                      color: HomaGramTheme.turquoise, size: 29),
                )),
              ],
            ),
          ),
        ),
      ),
      Expanded(
        child: _loadingInitial
            ? const Center(child: CircularProgressIndicator())
            : _loadError != null
                ? _stateMessage(
                    icon: Icons.cloud_off_outlined,
                    title: _t.feedLoadFailed,
                    message: _t.feedConnectionRetry,
                    action: HomaGramSpringPress(child: TextButton.icon(
                      onPressed: _refresh,
                      icon: const Icon(Icons.refresh),
                      label: Text(_t.feedRetry),
                    )),
                  )
                : _items.isEmpty
                    ? RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView(
                          controller: _scrollController,
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(28, 60, 28, 150),
                          children: [
                            const Icon(Icons.dynamic_feed_outlined, size: 62,
                                color: HomaGramTheme.turquoise),
                            const SizedBox(height: 18),
                            Text(_t.feedEmptyTitle, textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                            const SizedBox(height: 8),
                            Text(_t.feedEmptyMessage, textAlign: TextAlign.center,
                                style: const TextStyle(height: 1.8, color: Color(0xFF7A879B))),
                            const SizedBox(height: 14),
                            Center(child: HomaGramSpringPress(child: FilledButton.icon(
                              onPressed: _createPost,
                              icon: const Icon(Icons.add),
                              label: Text(_t.feedCreateFirstPost),
                            ))),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView.separated(
                          controller: _scrollController,
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                          itemCount: _items.length + (_loadingMore ? 1 : 0),
                          separatorBuilder: (_, __) => const SizedBox(height: 12),
                          itemBuilder: (context, index) {
                            if (index >= _items.length) {
                              return const Padding(
                                padding: EdgeInsets.all(18),
                                child: Center(child: CircularProgressIndicator()),
                              );
                            }
                            return PostCard(
                              key: ValueKey(_items[index]['id']),
                              post: _items[index],
                              nextPost: index + 1 < _items.length ? _items[index + 1] : null,
                              onDeleted: _refresh,
                            );
                          },
                        ),
                      ),
      ),
    ],
  ));

  Widget _stateMessage({required IconData icon, required String title,
      required String message, Widget? action}) =>
      Center(child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 48, color: HomaGramTheme.turquoise),
          const SizedBox(height: 14),
          Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center,
              style: const TextStyle(height: 1.8, color: Color(0xFF7A879B))),
          if (action != null) action,
        ]),
      ));
}

class PostCard extends StatefulWidget {
  const PostCard({super.key, required this.post, this.nextPost, this.onDeleted, this.onSavedChanged});
  final Map<String, dynamic> post;
  final Map<String, dynamic>? nextPost;
  final VoidCallback? onDeleted;
  final VoidCallback? onSavedChanged;
  @override
  State<PostCard> createState() => _PostCardState();
}

class _PostCardState extends State<PostCard> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  bool _liked = false, _saved = false, _reposted = false, _busy = false, _heartBurst = false;
  Timer? _heartTimer;
  int _likes = 0, _comments = 0;
  String get _userId => AuthService.client.auth.currentUser!.id;
  String get _postId => widget.post['id'] as String;

  @override
  void initState() {
    super.initState();
    if (widget.post['_interaction_state_loaded'] == true) {
      _applyInitialInteractionState();
    } else {
      _loadInteractionState();
    }
  }

  void _applyInitialInteractionState() {
    _likes = (widget.post['_likes_count'] as int?) ?? 0;
    _comments = (widget.post['_comments_count'] as int?) ?? 0;
    _liked = widget.post['_liked_by_me'] == true;
    _saved = widget.post['_saved_by_me'] == true;
    _reposted = widget.post['_reposted_by_me'] == true;
  }

  @override
  void didUpdateWidget(covariant PostCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.post, widget.post) &&
        widget.post['_interaction_state_loaded'] == true) {
      _applyInitialInteractionState();
    }
  }

  Future<void> _loadInteractionState() async {
    try {
      final c = AuthService.client;
      final likes = await c.from('post_likes').select('user_id').eq('post_id', _postId);
      final comments = await c.from('post_comments').select('id').eq('post_id', _postId);
      final myLike = await c.from('post_likes').select('post_id')
          .eq('post_id', _postId).eq('user_id', _userId).maybeSingle();
      final mySave = await c.from('saved_posts').select('post_id')
          .eq('post_id', _postId).eq('user_id', _userId).maybeSingle();
      final myRepost = await c.from('post_reposts').select('post_id')
          .eq('post_id', _postId).eq('user_id', _userId).maybeSingle();
      if (!mounted) return;
      setState(() {
        _likes = likes.length;
        _comments = comments.length;
        _liked = myLike != null;
        _saved = mySave != null;
        _reposted = myRepost != null;
      });
    } catch (_) {}
  }

  Future<void> _toggle(String table, bool current, void Function(bool) update) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final q = AuthService.client.from(table);
      if (current) {
        await q.delete().eq('post_id', _postId).eq('user_id', _userId);
      } else {
        await q.insert({'post_id': _postId, 'user_id': _userId});
      }
      if (mounted) {
        update(!current);
        if (table == 'saved_posts') widget.onSavedChanged?.call();
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedActionFailed)));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _doubleTapLike() async {
    if (!_liked) await _like();
    if (!mounted) return;
    _heartTimer?.cancel();
    setState(() => _heartBurst = true);
    _heartTimer = Timer(const Duration(milliseconds: 720), () {
      if (mounted) setState(() => _heartBurst = false);
    });
  }

  @override
  void dispose() { _heartTimer?.cancel(); super.dispose(); }

  Future<void> _showLikes() async {
    try {
      final rows = await AuthService.client.from('post_likes')
          .select('user_id,created_at').eq('post_id', _postId)
          .order('created_at', ascending: false).limit(200);
      final ids = rows.map((r) => r['user_id'] as String).toSet().toList();
      final profiles = ids.isEmpty ? <dynamic>[] : await AuthService.client
          .from('profiles').select('id,username,display_name,avatar_path').inFilter('id', ids);
      final byId = {for (final p in profiles) p['id'] as String: Map<String,dynamic>.from(p)};
      final avatarUrls = <String,String>{};
      for (final p in profiles) {
        final path = p['avatar_path'] as String?;
        if (path != null && path.isNotEmpty) {
          try { avatarUrls[p['id'] as String] = await AuthService.client.storage.from('avatars').createSignedUrl(path, 1800); } catch (_) {}
        }
      }
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context, isScrollControlled: true, useSafeArea: true, showDragHandle: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        builder: (ctx) => SizedBox(
          height: MediaQuery.sizeOf(ctx).height * .62,
          child: Column(children: [
            Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
              child: Row(children: [
                const Icon(Icons.favorite_rounded, color: Colors.pinkAccent),
                const SizedBox(width: 9),
                Text(_t.feedLikesTitle, style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w900)),
                const Spacer(),
                Text('${rows.length}', style: const TextStyle(fontWeight: FontWeight.w800)),
              ])),
            Expanded(child: rows.isEmpty
              ? Center(child: Text(_t.feedNoLikes))
              : ListView.separated(
                  itemCount: rows.length, separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (ctx, i) {
                    final id = rows[i]['user_id'] as String;
                    final p = byId[id];
                    final name = (p?['display_name'] as String?)?.trim();
                    final username = p?['username'] as String?;
                    final label = name?.isNotEmpty == true ? name! : (username ?? _t.feedUserFallback);
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundImage: avatarUrls[id] == null ? null : NetworkImage(avatarUrls[id]!),
                        child: avatarUrls[id] == null ? Text(label.characters.first) : null,
                      ),
                      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: username == null ? null : Text('@$username'),
                    );
                  },
                )),
          ]),
        ),
      );
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedLikesLoadFailed)));
    }
  }

  Future<void> _like() => _toggle('post_likes', _liked, (v) {
    setState(() { _liked = v; _likes += v ? 1 : -1; });
  });

  Future<void> _commentsPage() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PostCommentsScreen(postId: _postId),
    ));
    _loadInteractionState();
  }

  Future<void> _share() async {
    final action = await showModalBottomSheet<String>(
      context: context, showDragHandle: true, useSafeArea: true,
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: EdgeInsets.fromLTRB(20, 8, 20, 14),
          child: Align(alignment: Alignment.centerRight,
            child: Text(_t.feedSharePost, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)))),
        ListTile(leading: const CircleAvatar(child: Icon(Icons.send_rounded)),
          title: Text(_t.feedSendToUsers),
          subtitle: Text(_t.feedChooseConversations),
          onTap: () => Navigator.pop(ctx, 'inside')),
        ListTile(leading: const CircleAvatar(child: Icon(Icons.link_rounded)),
          title: Text(_t.feedCopyLink),
          subtitle: Text(_t.feedShareOtherApps),
          onTap: () => Navigator.pop(ctx, 'copy')),
        ListTile(leading: const CircleAvatar(child: Icon(Icons.ios_share_rounded)),
          title: Text(_t.feedShareOtherApps),
          subtitle: Text(_t.feedSendWithApps),
          onTap: () => Navigator.pop(ctx, 'external')),
        const SizedBox(height: 10),
      ])),
    );
    if (!mounted || action == null) return;
    final link = Uri(scheme: 'homagram', host: 'post', path: '/$_postId');
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: link.toString()));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedLinkCopied)));
    } else if (action == 'external') {
      try {
        await SharePlus.instance.share(ShareParams(
          text: _t.feedShareText(link.toString()),
          subject: _t.feedShareSubject,
        ));
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t.feedShareUnavailable)));
      }
    } else if (action == 'inside') {
      final recipients = await showModalBottomSheet<List<Map<String, dynamic>>>(
        context: context, isScrollControlled: true, useSafeArea: true, showDragHandle: true,
        builder: (_) => const _PostShareSheet(),
      );
      if (!mounted || recipients == null || recipients.isEmpty) return;
      var sent = 0;
      for (final recipient in recipients) {
        try {
          final conversationId = await MessagingService.createDirectConversation(recipient['id'] as String);
          await MessagingService.sendTextMessage(
            conversationId, 'HOMAGRAM_POST:$_postId\n${_t.feedShareMessage}',
          );
          sent++;
        } catch (_) {}
      }
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(sent == 0 ? _t.feedSendFailed : _t.feedSentCount(sent))));
    }
  }

  Future<void> _editCaption() async {
    final controller = TextEditingController(text: widget.post['caption'] as String? ?? '');
    final value = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: Text(_t.feedEditCaption),
      content: TextField(controller: controller, autofocus: true, maxLength: 2200,
        minLines: 2, maxLines: 7, decoration: InputDecoration(hintText: _t.feedCaptionHint)),
      actions: [
        HomaGramSpringPress(child: TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t.feedCancel))),
        HomaGramSpringPress(child: FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()),
          child: Text(_t.feedSaveChanges))),
      ],
    ));
    controller.dispose();
    if (value == null || value.length > 2200) return;
    try {
      await AuthService.client.from('posts').update({'caption': value}).eq('id', _postId).eq('author_id', _userId);
      if (mounted) {
        setState(() => widget.post['caption'] = value);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t.feedPostUpdated)));
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedEditFailed)));
    }
  }

  Future<void> _deletePost() async {
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(_t.feedDeletePost),
      content: Text(_t.feedDeleteConfirm),
      actions: [
        HomaGramSpringPress(child: TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(_t.feedCancel))),
        HomaGramSpringPress(child: FilledButton(onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(backgroundColor: Colors.red),
          child: Text(_t.feedDelete))),
      ],
    ));
    if (confirmed != true) return;
    try {
      final path = widget.post['media_path'] as String?;
      await AuthService.client.from('posts').delete().eq('id', _postId).eq('author_id', _userId);
      if (path != null) {
        try { await AuthService.client.storage.from('post-media').remove([path]); } catch (_) {}
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t.feedPostDeleted)));
      widget.onDeleted?.call();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedDeleteFailed)));
    }
  }

  Future<void> _reportPost() async {
    final reasons = <String, String>{
      'harassment': _t.feedReportHarassment,
      'copied_content': _t.feedReportCopied,
      'copyright_claim': _t.feedReportCopyright,
      'violence': _t.feedReportViolence,
      'inappropriate': _t.feedReportInappropriate,
      'political_insult': _t.feedReportPolitical,
      'illegal_content': _t.feedReportIllegal,
      'spam': _t.feedReportSpam,
      'other': _t.feedReportOther,
    };
    final detailsController = TextEditingController();
    final rightsHolderController = TextEditingController();
    String? selectedReason;
    String? rightsOwner;
    final report = await showModalBottomSheet<Map<String, String>>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheetState) => Padding(
        padding: EdgeInsets.fromLTRB(18, 8, 18, 18 + MediaQuery.viewInsetsOf(ctx).bottom),
        child: SafeArea(child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_t.feedReportTitle, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
            const SizedBox(height: 7),
            Text(_t.feedReportInstructions,
              style: TextStyle(fontSize: 12, height: 1.7)),
            const SizedBox(height: 10),
            ...reasons.entries.map((e) => RadioListTile<String>(
              value: e.key, groupValue: selectedReason, dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(e.value, style: const TextStyle(fontSize: 13)),
              onChanged: (value) => setSheetState(() {
                selectedReason = value;
                if (value != 'copyright_claim') rightsOwner = null;
              }),
            )),
            if (selectedReason == 'copyright_claim') ...[
              const Divider(height: 18),
              Text(_t.feedCopyrightOwner,
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              RadioListTile<String>(
                value: 'self', groupValue: rightsOwner, dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(_t.feedIAmOwner),
                onChanged: (v) => setSheetState(() => rightsOwner = v),
              ),
              RadioListTile<String>(
                value: 'third_party', groupValue: rightsOwner, dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(_t.feedOtherOwner),
                onChanged: (v) => setSheetState(() => rightsOwner = v),
              ),
              if (rightsOwner == 'third_party')
                TextField(
                  controller: rightsHolderController,
                  maxLength: 160,
                  decoration: InputDecoration(
                    labelText: _t.feedOwnerName,
                    border: OutlineInputBorder(),
                  ),
                ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: detailsController, maxLength: 1000, minLines: 2, maxLines: 4,
              decoration: InputDecoration(
                labelText: _t.feedReportDetails,
                hintText: _t.feedReportDetailsHint,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: selectedReason == null ||
                  (selectedReason == 'copyright_claim' && rightsOwner == null)
                ? null : () => Navigator.pop(ctx, {
                  'reason': selectedReason!,
                  'details': detailsController.text.trim(),
                  'rights_owner': rightsOwner ?? '',
                  'rights_holder_name': rightsHolderController.text.trim(),
                }),
              child: Text(_t.feedSubmitReport),
            ),
          ],
        ))),
      )),
    );
    detailsController.dispose();
    rightsHolderController.dispose();
    if (report == null) return;
    try {
      await AuthService.client.from('post_reports').insert({
        'post_id': _postId,
        'reporter_id': _userId,
        'reason': report['reason'],
        'details': (report['details'] ?? '').isEmpty ? null : report['details'],
        'rights_owner': (report['rights_owner'] ?? '').isEmpty ? null : report['rights_owner'],
        'rights_holder_name': (report['rights_holder_name'] ?? '').isEmpty ? null : report['rights_holder_name'],
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedReportSuccess)));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedReportFailed)));
    }
  }

  Future<void> _menu() async {
    final choice = await showModalBottomSheet<String>(context: context, showDragHandle: true,
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: Icon(_saved ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined),
          title: Text(_saved ? _t.feedUnsave : _t.feedSave),
          onTap: () => Navigator.pop(ctx, 'save')),
        ListTile(leading: Icon(_reposted ? Icons.repeat_on : Icons.repeat),
          title: Text(_reposted ? _t.feedUndoRepost : _t.feedRepost),
          onTap: () => Navigator.pop(ctx, 'repost')),
        ListTile(leading: const Icon(Icons.ios_share_outlined), title: Text(_t.feedSendPost),
          onTap: () => Navigator.pop(ctx, 'share')),
        if (widget.post['author_id'] == _userId) ...[
          const Divider(height: 1),
          ListTile(leading: const Icon(Icons.edit_outlined), title: Text(_t.feedEditCaption),
            onTap: () => Navigator.pop(ctx, 'edit')),
          ListTile(leading: const Icon(Icons.delete_outline, color: Colors.red),
            title: Text(_t.feedDeletePost, style: TextStyle(color: Colors.red)),
            onTap: () => Navigator.pop(ctx, 'delete')),
        ] else
          ListTile(leading: const Icon(Icons.flag_outlined), title: Text(_t.feedReportPost),
            onTap: () => Navigator.pop(ctx, 'report')),
      ])));
    if (choice == 'save') await _toggle('saved_posts', _saved, (v) => setState(() => _saved = v));
    if (choice == 'repost') await _toggle('post_reposts', _reposted, (v) => setState(() => _reposted = v));
    if (choice == 'share') await _share();
    if (choice == 'edit') await _editCaption();
    if (choice == 'delete') await _deletePost();
    if (choice == 'report') await _reportPost();
  }

  Widget _taggedProfilesWidget(List<dynamic> rawProfiles) {
    final profiles = rawProfiles.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
    if (profiles.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: profiles.map((profile) {
          final avatar = profile['avatar_url'] as String?;
          final id = profile['id'] as String;
          final username = profile['username'] as String? ?? '';
          final displayName = profile['display_name'] as String? ?? username;
          return InkWell(
            borderRadius: BorderRadius.circular(28),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => PublicProfileScreen(userId: id))),
            child: Container(
              padding: const EdgeInsets.fromLTRB(6, 5, 11, 5),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .55),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .22)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                CircleAvatar(radius: 16,
                  backgroundImage: avatar == null ? null : NetworkImage(avatar),
                  child: avatar == null ? const Icon(Icons.person_outline_rounded, size: 16) : null),
                const SizedBox(width: 7),
                Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w900)),
                  Text('@' + username, textDirection: TextDirection.ltr,
                    style: const TextStyle(fontSize: 9, color: Color(0xFF8490A4))),
                ]),
              ]),
            ),
          );
        }).toList(),
      ),
    );
  }

  void _openHashtag(String tag) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ExploreScreen(initialQuery: tag),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final caption = (post['caption'] as String? ?? '').trim();
    final mediaUrl = post['media_url'] as String?;
    final mediaType = post['media_type'] as String?;
    final nextPost = widget.nextPost;
    final date = DateTime.tryParse(post['created_at'] as String? ?? '')?.toLocal();
    final dateText = date == null ? '' : persianDateTime(date);
    return Container(
      decoration: BoxDecoration(color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .16))),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(15, 14, 8, 12), child: Row(children: [
          InkWell(borderRadius: BorderRadius.circular(30),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => PublicProfileScreen(userId: post['author_id'] as String))),
            child: CircleAvatar(radius: 21, backgroundColor: const Color(0x223FD6D0),
              backgroundImage: post['author_avatar_url'] == null ? null : NetworkImage(post['author_avatar_url'] as String),
              child: post['author_avatar_url'] == null
                ? const Icon(Icons.person_outline_rounded, color: HomaGramTheme.turquoise) : null)),
          const SizedBox(width: 11),
          Expanded(child: InkWell(onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => PublicProfileScreen(userId: post['author_id'] as String))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: Text(post['author_display_name'] as String? ?? _t.feedUserFallback,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                const SizedBox(width: 4),
                HomaGramVerifiedBadge(userId: post['author_id'] as String?),
              ]),
              Text('@${post['author_username'] ?? _t.feedUserFallback} • $dateText', textDirection: TextDirection.ltr,
                style: const TextStyle(fontSize: 10, color: Color(0xFF8490A4))),
            ]))),
          HomaGramSpringPress(child: IconButton(onPressed: _menu, icon: const Icon(Icons.more_horiz_rounded, color: Color(0xFF8490A4)))),
        ])),
        if (caption.isNotEmpty || mediaUrl != null || post['media_unavailable'] == true)
          GestureDetector(
            onDoubleTap: _doubleTapLike,
            child: Stack(alignment: Alignment.center, children: [
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (caption.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: LinkifiedText(text: caption, onHashtagTap: _openHashtag, style: const TextStyle(height: 1.85, fontSize: 13))),
                _taggedProfilesWidget(post['mentioned_profiles'] as List? ?? const []),
                if (mediaUrl != null) mediaType == 'video' ? _FeedVideo(
                  url: mediaUrl,
                  coverUrl: post['cover_url'] as String?,
                  storagePath: post['media_path'] as String?,
                  userId: _userId,
                  nextUrl: nextPost != null && nextPost['media_type'] == 'video'
                      ? nextPost['media_url'] as String? : null,
                  nextStoragePath: nextPost != null && nextPost['media_type'] == 'video'
                      ? nextPost['media_path'] as String? : null,
                )
                  : Image.network(mediaUrl, fit: BoxFit.cover,
                    loadingBuilder: (context, child, progress) => progress == null ? child
                      : const AspectRatio(aspectRatio: 1, child: Center(child: CircularProgressIndicator())),
                    errorBuilder: (_, __, ___) => const _MediaError()),
                if (post['media_unavailable'] == true) const _MediaError(),
              ]),
              IgnorePointer(child: AnimatedOpacity(
                opacity: _heartBurst ? 1 : 0,
                duration: const Duration(milliseconds: 140),
                child: AnimatedScale(
                  scale: _heartBurst ? 1 : .35,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  child: const Icon(Icons.favorite_rounded, size: 92, color: Colors.white,
                    shadows: [Shadow(color: Colors.black45, blurRadius: 18)]),
                ),
              )),
            ]),
          ),
        Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 8), child: Row(children: [
          GestureDetector(
            onLongPress: _showLikes,
            child: HomaGramSpringPress(child: TextButton.icon(onPressed: _busy ? null : _like,
              icon: Icon(_liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                color: _liked ? Colors.redAccent : const Color(0xFF8792A5), size: 20),
              label: Text('${_t.feedLike} $_likes'))),
          ),
          HomaGramSpringPress(child: TextButton.icon(onPressed: _commentsPage,
            icon: const Icon(Icons.mode_comment_outlined, size: 19),
            label: Text('${_t.feedComment} $_comments'))),
          const Spacer(),
          HomaGramSpringPress(child: IconButton(tooltip: _t.feedSend, onPressed: _share, icon: const Icon(Icons.send_outlined))),
        ])),
      ]),
    );
  }
}


class _PostShareSheet extends StatefulWidget {
  const _PostShareSheet();
  @override
  State<_PostShareSheet> createState() => _PostShareSheetState();
}

class _PostShareSheetState extends State<_PostShareSheet> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  final _controller = TextEditingController();
  final Map<String, Map<String, dynamic>> _selectedUsers = {};
  List<Map<String, dynamic>> _users = [];
  bool _loading = false;
  Timer? _debounce;
  String? _error;

  @override
  void dispose() { _debounce?.cancel(); _controller.dispose(); super.dispose(); }

  void _searchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(value));
  }

  Future<void> _search(String value) async {
    final term = value.trim();
    if (term.length < 2) {
      if (mounted) setState(() { _users = []; _error = null; });
      return;
    }
    setState(() => _loading = true);
    try {
      final client = AuthService.client;
      final uid = client.auth.currentUser!.id;
      final byUsername = await client.from('profiles').select('id,username,display_name,avatar_path')
        .neq('id', uid).ilike('username', '%$term%').limit(20);
      final byName = await client.from('profiles').select('id,username,display_name,avatar_path')
        .neq('id', uid).ilike('display_name', '%$term%').limit(20);
      final merged = <String, Map<String, dynamic>>{};
      for (final row in [...byUsername, ...byName]) {
        merged[row['id'] as String] = Map<String, dynamic>.from(row);
      }
      final results = merged.values.take(30).toList();
      await Future.wait(results.map((user) async {
        final path = user['avatar_path'] as String?;
        if (path == null || path.isEmpty) return;
        try {
          user['avatar_url'] = await client.storage.from('avatars').createSignedUrl(path, 1800);
        } catch (_) {
          user['avatar_url'] = null;
        }
      }));
      if (!mounted) return;
      setState(() { _users = results; _error = null; _loading = false; });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = _t.feedUserSearchFailed; });
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .72,
      child: Column(children: [
        Padding(padding: EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Align(alignment: Alignment.centerRight,
            child: Text(_t.feedSelectRecipients, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            controller: _controller, onChanged: _searchChanged,
            decoration: InputDecoration(
              hintText: _t.feedSearchUsersHint,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: HomaGramSpringPress(child: IconButton(onPressed: () { _controller.clear(); _search(''); },
                icon: const Icon(Icons.close_rounded))),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ),
        if (_selectedUsers.isNotEmpty)
          Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Align(alignment: Alignment.centerRight,
              child: Text(_t.feedSelectedPeople(_selectedUsers.length),
                style: const TextStyle(fontWeight: FontWeight.w700)))),
        Expanded(child: _loading ? Center(child: CircularProgressIndicator())
          : _error != null ? Center(child: Text(_error!))
          : _users.isEmpty ? Center(child: Text(_t.feedSearchUsersPrompt))
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _users.length,
              separatorBuilder: (_, __) => const Divider(height: 1, indent: 70),
              itemBuilder: (context, index) {
                final user = _users[index];
                final id = user['id'] as String;
                final selected = _selectedUsers.containsKey(id);
                final name = (user['display_name'] as String?)?.trim();
                final username = (user['username'] as String?)?.trim() ?? '';
                final label = name != null && name.isNotEmpty ? name : username;
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                    backgroundImage: user['avatar_url'] is String
                        ? NetworkImage(user['avatar_url'] as String)
                        : null,
                    child: user['avatar_url'] is String ? null : Text(
                      label.isEmpty ? '?' : label.characters.first.toUpperCase()),
                  ),
                  title: Text(name != null && name.isNotEmpty ? name : '@$username',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('@$username', textDirection: TextDirection.ltr),
                  trailing: Checkbox(value: selected, onChanged: (_) => setState(() {
                    selected ? _selectedUsers.remove(id) : _selectedUsers[id] = user;
                  })),
                  onTap: () => setState(() {
                    selected ? _selectedUsers.remove(id) : _selectedUsers[id] = user;
                  }),
                );
              },
            )),
        SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
          child: SizedBox(width: double.infinity,
            child: HomaGramSpringPress(child: FilledButton.icon(
              onPressed: _selectedUsers.isEmpty ? null : () {
                Navigator.pop(context, _selectedUsers.values.toList());
              },
              icon: const Icon(Icons.send_rounded),
              label: Text(_t.feedSendToCount(_selectedUsers.length)),
            )),
          ),
        )),
      ]),
    ),
  );
}

class PostCommentsScreen extends StatefulWidget {
  const PostCommentsScreen({required this.postId, super.key});
  final String postId;
  @override
  State<PostCommentsScreen> createState() => _PostCommentsScreenState();
}

class _PostCommentsScreenState extends State<PostCommentsScreen> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  final _controller = TextEditingController();
  List<Map<String, dynamic>> _comments = [];
  bool _loading = true, _sending = false;
  String? _replyTo;
  String? _replyName;
  bool _likeBusy = false;
  bool _voiceRecording = false;
  String? _postOwnerId;
  final Set<String> _deletingCommentIds = <String>{};
  final GlobalKey _voiceRecorderKey = GlobalKey();
  String get _uid => AuthService.client.auth.currentUser!.id;

  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() { _controller.dispose(); super.dispose(); }

  Future<void> _load() async {
    try {
      final post = await AuthService.client.from('posts')
          .select('author_id').eq('id', widget.postId).maybeSingle();
      final rows = await AuthService.client.from('post_comments')
        .select('id,user_id,parent_id,body,created_at,audio_path,audio_duration_ms,watch_session_id')
        .eq('post_id', widget.postId).order('created_at');
      final ids = rows.map((e) => e['user_id'] as String).toSet().toList();
      final profiles = ids.isEmpty ? <dynamic>[] : await AuthService.client.from('profiles')
        .select('id,username,display_name,avatar_path').inFilter('id', ids);
      final map = {for (final p in profiles) p['id'] as String: Map<String,dynamic>.from(p)};
      final audioPaths = rows.map((e) => e['audio_path'] as String?)
        .whereType<String>().toSet();
      final audioUrls = <String, String>{};
      for (final path in audioPaths) {
        try {
          audioUrls[path] = await AuthService.client.storage
              .from('post-audio').createSignedUrl(path, 3600);
        } catch (_) {}
      }
      final commentIds = rows.map((e) => e['id'] as String).toList();
      final likes = commentIds.isEmpty ? <dynamic>[] : await AuthService.client.from('post_comment_likes')
        .select('comment_id,user_id').inFilter('comment_id', commentIds);
      final likeCounts = <String,int>{};
      final myLikes = <String>{};
      for (final like in likes) {
        final id = like['comment_id'] as String;
        likeCounts[id] = (likeCounts[id] ?? 0) + 1;
        if (like['user_id'] == _uid) myLikes.add(id);
      }
      final avatarPaths = profiles.map((p) => p['avatar_path'] as String?).whereType<String>().toSet();
      final avatarUrls = <String,String>{};
      for (final path in avatarPaths) {
        try { avatarUrls[path] = await AuthService.client.storage.from('avatars').createSignedUrl(path, 3600); } catch (_) {}
      }
      if (!mounted) return;
      setState(() { _postOwnerId = post?['author_id'] as String?; _comments = rows.map((r) {
        final m = Map<String,dynamic>.from(r);
        m['profile'] = map[m['user_id']];
        final audioPath = m['audio_path'] as String?;
        m['audio_url'] = audioPath == null ? null : audioUrls[audioPath];
        m['like_count'] = likeCounts[m['id']] ?? 0;
        m['liked_by_me'] = myLikes.contains(m['id']);
        final avatarPath = (m['profile'] as Map<String,dynamic>?)?['avatar_path'] as String?;
        m['avatar_url'] = avatarPath == null ? null : avatarUrls[avatarPath];
        return m;
      }).toList(); _loading = false; });
    } catch (_) { if (mounted) setState(() => _loading = false); }
  }

  Future<void> _toggleCommentLike(Map<String,dynamic> comment) async {
    if (_likeBusy) return;
    setState(() => _likeBusy = true);
    final id = comment['id'] as String;
    final liked = comment['liked_by_me'] == true;
    try {
      final query = AuthService.client.from('post_comment_likes');
      if (liked) {
        await query.delete().eq('comment_id', id).eq('user_id', _uid);
      } else {
        await query.insert({'comment_id': id, 'user_id': _uid});
      }
      if (mounted) setState(() {
        comment['liked_by_me'] = !liked;
        comment['like_count'] = ((comment['like_count'] as int?) ?? 0) + (liked ? -1 : 1);
      });
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedCommentLikeFailed)),
      );
    } finally { if (mounted) setState(() => _likeBusy = false); }
  }

  Future<void> _sendVoiceComment(Uint8List bytes, Duration duration) async {
    final path = '$_uid/${DateTime.now().microsecondsSinceEpoch}.m4a';
    try {
      final inserted = await AuthService.client.from('post_comments').insert({
        'post_id': widget.postId,
        'user_id': _uid,
        'parent_id': _replyTo,
        'body': null,
        'audio_path': path,
        'audio_duration_ms': duration.inMilliseconds,
      }).select('id').single();
      try {
        await AuthService.client.storage.from('post-audio').uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(
            contentType: 'audio/mp4',
            cacheControl: '3600',
            upsert: false,
          ),
        );
      } catch (_) {
        try {
          await AuthService.client.storage.from('post-audio').remove([path]);
        } catch (_) {}
        await AuthService.client.from('post_comments').delete()
            .eq('id', inserted['id'] as String).eq('user_id', _uid);
        rethrow;
      }
      if (!mounted) return;
      setState(() { _replyTo = null; _replyName = null; });
      await _load();
    } catch (error) {
      debugPrint('HomaGram voice comment failed: $error');
      rethrow;
    }
  }

  bool _canDeleteComment(Map<String, dynamic> comment) =>
      comment['user_id'] == _uid || _postOwnerId == _uid;

  Future<void> _deleteComment(Map<String, dynamic> comment) async {
    final id = comment['id'] as String;
    if (!_canDeleteComment(comment) || _deletingCommentIds.contains(id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف دیدگاه'),
        content: const Text('این دیدگاه و پاسخ‌های زیرمجموعه آن حذف شوند؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(_t.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingCommentIds.add(id));
    try {
      final descendants = <String>{id};
      var frontier = <String>{id};
      while (frontier.isNotEmpty) {
        final children = await AuthService.client.from('post_comments')
            .select('id').inFilter('parent_id', frontier.toList());
        final next = children.map((row) => row['id'] as String).toSet()
            .difference(descendants);
        descendants.addAll(next);
        frontier = next;
      }
      final audioRows = await AuthService.client.from('post_comments')
          .select('audio_path').inFilter('id', descendants.toList());
      final paths = audioRows.map((row) => row['audio_path'] as String?)
          .whereType<String>().toSet().toList();
      if (paths.isNotEmpty) {
        await AuthService.client.storage.from('post-audio').remove(paths);
      }
      await AuthService.client.from('post_comments').delete().eq('id', id);
      await _load();
    } catch (error) {
      debugPrint('HomaGram comment delete failed: $error');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('حذف دیدگاه انجام نشد.')),
      );
    } finally {
      if (mounted) setState(() => _deletingCommentIds.remove(id));
    }
  }

  Future<void> _send() async {
    final body = _controller.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await AuthService.client.from('post_comments').insert({
        'post_id': widget.postId, 'user_id': _uid, 'parent_id': _replyTo, 'body': body,
      });
      _controller.clear(); _replyTo = null; _replyName = null; await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.feedCommentFailed)));
    } finally { if (mounted) setState(() => _sending = false); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_t.feedCommentsTitle)),
    body: Column(children: [
      Expanded(child: _loading ? Center(child: CircularProgressIndicator())
        : _comments.isEmpty ? Center(child: Text(_t.feedNoComments))
        : ListView.builder(padding: const EdgeInsets.all(14), itemCount: _comments.length,
          itemBuilder: (context, i) {
            final c = _comments[i], p = c['profile'] as Map<String,dynamic>?;
            final createdAt = DateTime.tryParse(c['created_at']?.toString() ?? '')?.toLocal();
            final isReply = c['parent_id'] != null;
            return Padding(padding: EdgeInsets.only(bottom: 12, right: isReply ? 28 : 0),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardTheme.color,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .42)),
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .035), blurRadius: 14, offset: const Offset(0, 5))],
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  CircleAvatar(
                    radius: 19,
                    backgroundImage: c['avatar_url'] == null ? null : NetworkImage(c['avatar_url'] as String),
                    child: c['avatar_url'] == null
                        ? Text(((p?['display_name'] as String?) ?? 'U').characters.first)
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(child: Text(p?['display_name'] as String? ?? _t.feedUserFallback,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                      const SizedBox(width: 4),
                      HomaGramVerifiedBadge(userId: c['user_id'] as String?),
                    ]),
                    if (c['watch_session_id'] != null) ...[
                      const SizedBox(height: 3),
                      const Text('از تماشای دونفره',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700,
                          color: Color(0xFF3195F5))),
                    ],
                    const SizedBox(height: 5),
                    if (c['body'] != null)
                      Text(c['body'] as String, style: const TextStyle(height: 1.75, fontSize: 13)),
                    if (c['audio_path'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 5, bottom: 4),
                        child: c['audio_url'] == null
                            ? const Text('وویس در دسترس نیست', style: TextStyle(fontSize: 11))
                            : VoiceMessagePlayer(
                                url: c['audio_url'] as String,
                                durationMs: c['audio_duration_ms'] as int?,
                                compact: true,
                              ),
                      ),
                    const SizedBox(height: 7),
                    Row(children: [
                      Text(createdAt == null ? '' : persianDateTime(createdAt),
                        style: const TextStyle(fontSize: 10, color: Color(0xFF8490A4))),
                      const Spacer(),
                      InkWell(onTap: () => _toggleCommentLike(c), child: Row(children: [
                        Icon(c['liked_by_me'] == true ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                          color: c['liked_by_me'] == true ? Colors.redAccent : const Color(0xFF8490A4), size: 17),
                        const SizedBox(width: 4),
                        Text('${c['like_count'] ?? 0}', style: const TextStyle(fontSize: 11)),
                      ])),
                      const SizedBox(width: 12),
                      HomaGramSpringPress(child: TextButton(
                        onPressed: () => setState(() {
                          _replyTo = c['parent_id'] == null ? c['id'] as String : c['parent_id'] as String;
                          _replyName = p?['display_name'] as String? ?? _t.feedUserFallback;
                        }),
                        child: Text(_t.feedReply),
                      )),
                      if (_canDeleteComment(c))
                        IconButton(
                          tooltip: 'حذف دیدگاه',
                          visualDensity: VisualDensity.compact,
                          onPressed: _deletingCommentIds.contains(c['id'])
                              ? null
                              : () => _deleteComment(c),
                          icon: _deletingCommentIds.contains(c['id'])
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.delete_outline_rounded, size: 18),
                        ),
                    ]),
                  ])),
                ]),
              ));
          })),
      SafeArea(top: false, child: Padding(padding: const EdgeInsets.all(12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_replyTo != null) Row(children: [
            Expanded(child: Text(_t.feedReplyTo(_replyName!), style: const TextStyle(fontSize: 12))),
            HomaGramSpringPress(child: IconButton(onPressed: () => setState(() { _replyTo = null; _replyName = null; }),
              icon: const Icon(Icons.close, size: 18))),
          ]),
          Row(children: [
            if (!_voiceRecording) ...[
              Expanded(child: TextField(controller: _controller, minLines: 1, maxLines: 4,
                maxLength: 2000, decoration: InputDecoration(hintText: _t.feedCommentHint))),
              HomaGramSpringPress(child: IconButton(onPressed: _sending ? null : _send,
                icon: _sending ? const SizedBox(width: 18,height:18,child:CircularProgressIndicator(strokeWidth:2))
                  : const Icon(Icons.send_rounded, color: HomaGramTheme.turquoise))),
              const SizedBox(width: 5),
              SizedBox(width: 48, child: VoiceRecorderButton(
                key: _voiceRecorderKey,
                enabled: !_sending,
                onRecordingChanged: (value) {
                  if (mounted && _voiceRecording != value) {
                    setState(() => _voiceRecording = value);
                  }
                },
                onSend: _sendVoiceComment,
              )),
            ] else
              Expanded(child: VoiceRecorderButton(
                key: _voiceRecorderKey,
                enabled: !_sending,
                onRecordingChanged: (value) {
                  if (mounted && _voiceRecording != value) {
                    setState(() => _voiceRecording = value);
                  }
                },
                onSend: _sendVoiceComment,
              )),
          ]),
        ]))),
    ]),
  );
}

class _FeedVideo extends StatefulWidget {
  const _FeedVideo({
    required this.url,
    this.coverUrl,
    this.storagePath,
    required this.userId,
    this.nextUrl,
    this.nextStoragePath,
  });
  final String url;
  final String? coverUrl;
  final String? storagePath;
  final String userId;
  final String? nextUrl;
  final String? nextStoragePath;

  @override
  State<_FeedVideo> createState() => _FeedVideoState();
}

class _FeedVideoState extends State<_FeedVideo> {
  VideoPlayerController? _controller;
  late final Future<void> _initialized;
  bool _hasStarted = false;

  @override
  void initState() {
    super.initState();
    _initialized = _initialize();
  }

  Future<void> _initialize() async {
    VideoPlayerController controller;
    var usingCache = false;
    if (widget.storagePath != null && widget.storagePath!.isNotEmpty) {
      try {
        final cached = await StoryVideoCache.getCached(
          storagePath: widget.storagePath!,
          userId: widget.userId,
        );
        if (cached != null) {
          controller = VideoPlayerController.file(cached);
          usingCache = true;
        } else {
          controller = VideoPlayerController.networkUrl(Uri.parse(widget.url));
        }
      } catch (_) {
        controller = VideoPlayerController.networkUrl(Uri.parse(widget.url));
      }
    } else {
      controller = VideoPlayerController.networkUrl(Uri.parse(widget.url));
    }
    _controller = controller;
    final initialization = controller.initialize();
    if (!usingCache && widget.storagePath != null && widget.storagePath!.isNotEmpty) {
      unawaited(StoryVideoCache.prefetch(
        url: widget.url,
        storagePath: widget.storagePath!,
        userId: widget.userId,
      ));
    }
    if (widget.nextUrl != null && widget.nextStoragePath != null) {
      unawaited(StoryVideoCache.prefetch(
        url: widget.nextUrl!,
        storagePath: widget.nextStoragePath!,
        userId: widget.userId,
      ));
    }
    await initialization;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _initialized,
    builder: (context, snapshot) {
      final controller = _controller;
      if (snapshot.hasError) {
        if (widget.coverUrl != null) {
          return Image.network(widget.coverUrl!, fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const _MediaError());
        }
        return const _MediaError();
      }
      if (snapshot.connectionState != ConnectionState.done || controller == null) {
        if (widget.coverUrl != null) {
          return Image.network(widget.coverUrl!, width: double.infinity,
            fit: BoxFit.contain,
            loadingBuilder: (context, child, progress) => progress == null
                ? child
                : const SizedBox(height: 180,
                    child: Center(child: CircularProgressIndicator())),
            errorBuilder: (_, __, ___) => const _MediaError());
        }
        return const AspectRatio(
          aspectRatio: 9 / 16,
          child: Center(child: CircularProgressIndicator()),
        );
      }
      return GestureDetector(
        onTap: () => setState(() {
          if (controller.value.isPlaying) {
            controller.pause();
          } else {
            _hasStarted = true;
            controller.play();
          }
        }),
        child: AspectRatio(
          aspectRatio: controller.value.aspectRatio,
          child: Stack(alignment: Alignment.center, children: [
            VideoPlayer(controller),
            if (!_hasStarted && widget.coverUrl != null)
              Positioned.fill(child: Image.network(widget.coverUrl!, fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox.shrink())),
            if (!controller.value.isPlaying)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: const BoxDecoration(color: Color(0x88000000), shape: BoxShape.circle),
                child: const Icon(Icons.play_arrow_rounded, size: 38, color: Colors.white,
                  shadows: [Shadow(color: Colors.black54, blurRadius: 8)]),
              ),
            if (_hasStarted)
              Positioned(
                left: 8, right: 8, bottom: 8,
                child: VideoProgressIndicator(controller, allowScrubbing: true,
                    colors: const VideoProgressColors(playedColor: HomaGramTheme.turquoise)),
              ),
          ]),
        ),
      );
    },
  );
}

class _MediaError extends StatelessWidget {
  const _MediaError();
  @override
  Widget build(BuildContext context) => Container(
    height: 180,
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Center(child: Icon(Icons.broken_image_outlined, size: 38, color: Color(0xFF8490A4))),
  );
}
