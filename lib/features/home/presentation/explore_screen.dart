import 'package:homagram/app/presentation/homagram_branding.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../../../app/theme/app_theme.dart';
import '../../auth/data/auth_service.dart';
import 'public_profile_screen.dart';
import 'reels_screen.dart';
import 'feed_screen.dart' show PostCommentsScreen;
import '../../messaging/data/messaging_service.dart';
import '../../messaging/presentation/chat_screen.dart';

class ExploreScreen extends StatefulWidget {
  const ExploreScreen({super.key, this.initialQuery});
  final String? initialQuery;
  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends State<ExploreScreen> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  final _search = TextEditingController();
  Timer? _debounce;
  Timer? _autoRefreshTimer;
  bool _viewerOpen = false;
  bool _refreshInProgress = false;
  List<Map<String, dynamic>> _posts = [];
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _communities = [];
  List<String> _hashtags = [];
  bool _loading = true, _searching = false, _popular = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialQuery;
    if (initial != null && initial.isNotEmpty) _search.text = initial;
    _load(term: initial);
    _autoRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted || _viewerOpen || _loading || _search.text.trim().isNotEmpty) return;
      _load(term: '', silent: true);
    });
  }
  @override
  void dispose() { _debounce?.cancel(); _autoRefreshTimer?.cancel(); _search.dispose(); super.dispose(); }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _load(term: value));
  }

  Future<void> _load({String? term, bool silent = false}) async {
    if (_refreshInProgress) return;
    _refreshInProgress = true;
    final query = (term ?? _search.text).trim();
    if (mounted) {
      setState(() {
        if (!silent) _loading = true;
        _searching = query.isNotEmpty;
        if (!silent) _error = null;
      });
    }
    try {
      final client = AuthService.client;
      var postQuery = client.from('posts').select(
        'id,author_id,author_username,author_display_name,caption,media_path,media_type,cover_path,created_at,is_reel'
      ).eq('is_public', true);
      if (query.isNotEmpty) {
        final hashtag = query.startsWith('#') ? query.substring(1) : query;
        postQuery = postQuery.ilike('caption', query.startsWith('#') ? '%#$hashtag%' : '%$query%');
      }
      final rows = await postQuery.order('created_at', ascending: false).limit(60);
      final ids = rows.map((r) => r['id'] as String).toList();
      final authorIds = rows.map((r) => r['author_id'] as String).toSet().toList();
      final profileRows = authorIds.isEmpty ? <dynamic>[] : await client.from('profiles')
        .select('id,avatar_path').inFilter('id', authorIds);
      final avatarPathById = {
        for (final profile in profileRows)
          profile['id'] as String: profile['avatar_path'] as String?,
      };
      final likeRows = ids.isEmpty ? <dynamic>[] : await client.from('post_likes')
        .select('post_id').inFilter('post_id', ids);
      final counts = <String, int>{};
      for (final row in likeRows) {
        final id = row['post_id'] as String;
        counts[id] = (counts[id] ?? 0) + 1;
      }
      final posts = <Map<String, dynamic>>[];
      for (final row in rows) {
        final post = Map<String, dynamic>.from(row);
        post['like_count'] = counts[post['id']] ?? 0;
        final path = post['media_path'] as String?;
        if (path != null) {
          try { post['media_url'] = await client.storage.from('post-media').createSignedUrl(path, 3600); }
          catch (_) {}
        }
        final coverPath = post['cover_path'] as String?;
        if (coverPath != null) {
          try { post['cover_url'] = await client.storage.from('post-media').createSignedUrl(coverPath, 3600); }
          catch (_) {}
        }
        final avatarPath = avatarPathById[post['author_id'] as String];
        if (avatarPath != null && avatarPath.isNotEmpty) {
          try {
            post['avatar_url'] = await client.storage.from('avatars').createSignedUrl(avatarPath, 3600);
          } catch (_) {}
        }
        posts.add(post);
      }
      if (_popular) posts.sort((a, b) =>
        (b['like_count'] as int).compareTo(a['like_count'] as int));

      List<Map<String, dynamic>> users = [];
      if (query.isNotEmpty && !query.startsWith('#')) {
        final matches = await client.rpc('search_profiles_fuzzy', params: {
          'p_query': query,
          'p_limit': 20,
        });
        users = (matches as List)
            .map((user) => Map<String, dynamic>.from(user as Map))
            .toList();
        await Future.wait(users.map((user) async {
          final path = user['avatar_path'] as String?;
          if (path == null || path.isEmpty) return;
          try {
            user['avatar_url'] = await client.storage.from('avatars').createSignedUrl(path, 1800);
          } catch (_) {
            user['avatar_url'] = null;
          }
        }));
      }
      List<Map<String, dynamic>> communities = [];
      try {
        communities = await MessagingService.searchPublicCommunities(
          query: query, kind: 'all', limit: 20,
        );
      } catch (error) {
        debugPrint('Explore community search failed: $error');
      }
      final tags = <String>{};
      for (final post in posts) {
        final caption = post['caption'] as String? ?? '';
        for (final match in RegExp(r'#[\p{L}\p{N}_]{2,}', unicode: true).allMatches(caption)) {
          tags.add(match.group(0)!);
        }
      }
      if (!mounted) return;
      setState(() { _posts = posts; _users = users; _communities = communities; _hashtags = tags.take(12).toList(); _loading = false; _error = null; });
    } catch (_) {
      if (!mounted) return;
      setState(() { _loading = false; _error = _t.exploreLoadFailed; });
    } finally {
      _refreshInProgress = false;
    }
  }

  void _selectTag(String tag) { _search.text = tag; _load(term: tag); }

  Future<void> _openFollowSuggestions() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (_) => const _ExploreFollowSuggestionsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Text(_t.exploreTitle, style: TextStyle(fontWeight: FontWeight.w900)),
        actions: [HomaGramSpringPress(child: IconButton(onPressed: () => _load(), tooltip: _t.refresh,
          icon: const Icon(Icons.refresh_rounded))), const SizedBox(width: 4)],
      ),
      body: HomaGramEntrance(child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
          child: _ExploreSuggestionsEntry(onTap: _openFollowSuggestions),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          child: TextField(
            controller: _search, onChanged: _onSearchChanged,
            textInputAction: TextInputAction.search,
            onSubmitted: (value) => _load(term: value),
            decoration: InputDecoration(
              hintText: _t.exploreSearchHint,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _search.text.isEmpty ? null : HomaGramSpringPress(child: IconButton(
                onPressed: () { _search.clear(); _load(term: ''); },
                icon: const Icon(Icons.close_rounded))),
              filled: true, fillColor: colors.surfaceContainerHighest.withValues(alpha: .55),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(17), borderSide: BorderSide.none),
            ),
          ),
        ),
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            children: [
              ChoiceChip(label: Text(_t.exploreLatest), selected: !_popular,
                onSelected: (_) { setState(() => _popular = false); _load(); }),
              const SizedBox(width: 8),
              ChoiceChip(label: Text(_t.explorePopular), selected: _popular,
                onSelected: (_) { setState(() => _popular = true); _load(); }),
            ],
          ),
        ),
        if (!_searching && _hashtags.isNotEmpty)
          SizedBox(height: 48, child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
            scrollDirection: Axis.horizontal,
            children: _hashtags.map((tag) => Padding(
              padding: const EdgeInsets.only(left: 7),
              child: ActionChip(avatar: const Icon(Icons.tag_rounded, size: 16),
                label: Text(tag), onPressed: () => _selectTag(tag)),
            )).toList(),
          )),
        Expanded(
          child: _loading ? const Center(child: CircularProgressIndicator())
            : _error != null ? Center(child: Padding(
              padding: const EdgeInsets.all(26),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.cloud_off_rounded, size: 46), const SizedBox(height: 12),
                Text(_error!, textAlign: TextAlign.center),
                HomaGramSpringPress(child: TextButton.icon(onPressed: () => _load(), icon: const Icon(Icons.refresh), label: Text(_t.exploreRetry))),
              ]),
            ))
            : RefreshIndicator(
              onRefresh: () => _load(),
              child: CustomScrollView(slivers: [
                if (_communities.isNotEmpty) SliverToBoxAdapter(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Text(_t.exploreCommunities, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900))),
                    ..._communities.map((community) {
                      final isChannel = community['kind'] == 'channel';
                      final isMember = community['is_member'] == true;
                      final title = community['title'] as String? ?? (isChannel ? _t.exploreChannelFallback : _t.exploreGroupFallback);
                      return ListTile(
                        leading: CircleAvatar(child: Icon(isChannel ? Icons.campaign_outlined : Icons.groups_outlined)),
                        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('@${community['slug'] ?? ''} • ${_t.exploreMembersCount((community['member_count'] as num?)?.toInt() ?? 0)}'),
                        trailing: TextButton(
                          onPressed: () async {
                            try {
                              if (!isMember) {
                                if (isChannel) {
                                  await MessagingService.joinPublicChannel(community['conversation_id'] as String);
                                } else {
                                  await MessagingService.joinPublicGroup(community['conversation_id'] as String);
                                }
                              }
                              if (!mounted) return;
                              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) =>
                                ChatScreen(conversationId: community['conversation_id'] as String, title: title)));
                            } catch (_) {
                              if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(_t.exploreJoinFailed)));
                            }
                          },
                          child: Text(isMember ? _t.exploreOpen : _t.exploreJoin),
                        ),
                      );
                    }),
                  ]),
                ),
                if (_users.isNotEmpty) SliverToBoxAdapter(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Text(_t.explorePeople, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900))),
                    SizedBox(height: 90, child: ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      scrollDirection: Axis.horizontal, itemCount: _users.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 10),
                      itemBuilder: (context, index) {
                        final user = _users[index];
                        final name = (user['display_name'] as String?)?.trim();
                        final username = user['username'] as String? ?? '';
                        final label = name != null && name.isNotEmpty ? name : '@$username';
                        return SizedBox(width: 82, child: InkWell(
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => PublicProfileScreen(userId: user['id'] as String))),
                          child: Column(children: [
                            CircleAvatar(radius: 25,
                              backgroundColor: HomaGramTheme.turquoise.withValues(alpha: .15),
                              backgroundImage: user['avatar_url'] is String
                                  ? NetworkImage(user['avatar_url'] as String) : null,
                              child: user['avatar_url'] is String ? null
                                  : Text(label.characters.first, style: const TextStyle(fontWeight: FontWeight.w900))),
                            const SizedBox(height: 5),
                            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 10))),
                              HomaGramVerifiedBadge(userId: user['id'] as String?, size: 12),
                            ]),
                            Text('@$username', maxLines: 1, overflow: TextOverflow.ellipsis,
                              textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 9, color: Color(0xFF8490A4))),
                          ]),
                        ));
                      },
                    )),
                  ]),
                ),
                SliverToBoxAdapter(child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: Text(_searching ? _t.explorePostResults : _t.explorePublicPosts,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                )),
                if (_posts.isEmpty)
                  SliverFillRemaining(hasScrollBody: false,
                    child: Center(child: Text(_t.exploreNoContent)))
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(2, 0, 2, 18),
                    sliver: SliverGrid(
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3, crossAxisSpacing: 2, mainAxisSpacing: 2, childAspectRatio: .92),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _postTile(_posts[index]), childCount: _posts.length),
                    ),
                  ),
              ]),
            ),
        ),
      ])),
    );
  }

  Widget _postTile(Map<String, dynamic> post) {
    final mediaUrl = post['media_type'] == 'video' ? (post['cover_url'] as String? ?? post['media_url'] as String?) : post['media_url'] as String?;
    final caption = (post['caption'] as String? ?? '').trim();
    return GestureDetector(
      onTap: () async {
        final isVideo = post['media_type'] == 'video' || post['is_reel'] == true;
        _viewerOpen = true;
        try {
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => isVideo
                ? ReelsScreen(initialReelId: post['id'] as String)
                : _ExplorePostViewer(posts: _posts, initialIndex: _posts.indexOf(post)),
          ));
        } finally {
          _viewerOpen = false;
        }
      },
      child: Stack(fit: StackFit.expand, children: [
        if (mediaUrl != null)
          Image.network(mediaUrl, fit: BoxFit.cover, errorBuilder: (_, __, ___) => _textTile(caption))
        else _textTile(caption),
        Positioned(left: 5, bottom: 5, child: DecoratedBox(
          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.favorite_rounded, size: 11, color: Colors.white),
              const SizedBox(width: 3),
              Text("${post['like_count'] ?? 0}", style: const TextStyle(color: Colors.white, fontSize: 10)),
            ]),
          ),
        )),
        if (post['media_type'] == 'video')
          Positioned(right: 6, top: 6,
            child: Icon(Icons.video_collection_rounded,
              color: Colors.white, size: 22)),
      ]),
    );
  }

  Widget _textTile(String caption) => Container(
    color: HomaGramTheme.navy, padding: const EdgeInsets.all(9), alignment: Alignment.center,
    child: Text(caption.isEmpty ? 'HomaGram' : caption, maxLines: 7,
      overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
      style: const TextStyle(color: Colors.white, fontSize: 10, height: 1.5)),
  );
}


class _ExplorePostViewer extends StatefulWidget {
  const _ExplorePostViewer({required this.posts, required this.initialIndex});
  final List<Map<String, dynamic>> posts;
  final int initialIndex;

  @override
  State<_ExplorePostViewer> createState() => _ExplorePostViewerState();
}

class _ExplorePostViewerState extends State<_ExplorePostViewer> {
  late final PageController _controller = PageController(initialPage: widget.initialIndex);
  late int _activeIndex = widget.initialIndex;
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Stack(children: [
      PageView.builder(
        controller: _controller,
        scrollDirection: Axis.vertical,
        itemCount: widget.posts.length,
        onPageChanged: (index) => setState(() => _activeIndex = index),
        itemBuilder: (context, index) => _ExplorePostPage(
          key: ValueKey(widget.posts[index]['id']),
          post: widget.posts[index],
          isActive: index == _activeIndex,
        ),
      ),
      SafeArea(
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
              style: IconButton.styleFrom(backgroundColor: Colors.black45),
            ),
          ),
        ),
      ),
      SafeArea(
        child: Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 18, 16, 0),
            child: Text(AppLocalizations.of(context)!.exploreTab, style: const TextStyle(
              color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800,
              shadows: [Shadow(color: Colors.black87, blurRadius: 8)],
            )),
          ),
        ),
      ),
    ]),
  );
}

class _ExplorePostPage extends StatefulWidget {
  const _ExplorePostPage({super.key, required this.post, required this.isActive});
  final Map<String, dynamic> post;
  final bool isActive;

  @override
  State<_ExplorePostPage> createState() => _ExplorePostPageState();
}

class _ExplorePostPageState extends State<_ExplorePostPage> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  VideoPlayerController? _video;
  bool _videoReady = false;
  bool _muted = true;
  bool _liked = false, _saved = false, _reposted = false, _busy = false;
  int _likes = 0, _comments = 0;
  String get _postId => widget.post['id'] as String;
  String get _uid => AuthService.client.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _likes = (widget.post['like_count'] as int?) ?? 0;
    _loadInteractions();
  }

  Future<void> _loadInteractions() async {
    try {
      final c = AuthService.client;
      final results = await Future.wait<dynamic>([
        c.from('post_likes').select('user_id').eq('post_id', _postId),
        c.from('post_comments').select('id').eq('post_id', _postId),
        c.from('post_likes').select('post_id').eq('post_id', _postId).eq('user_id', _uid).maybeSingle(),
        c.from('saved_posts').select('post_id').eq('post_id', _postId).eq('user_id', _uid).maybeSingle(),
        c.from('post_reposts').select('post_id').eq('post_id', _postId).eq('user_id', _uid).maybeSingle(),
      ]);
      if (!mounted) return;
      setState(() {
        _likes = (results[0] as List).length;
        _comments = (results[1] as List).length;
        _liked = results[2] != null;
        _saved = results[3] != null;
        _reposted = results[4] != null;
        widget.post['like_count'] = _likes;
      });
    } catch (_) {}
  }

  Future<void> _toggleLike() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final q = AuthService.client.from('post_likes');
      if (_liked) {
        await q.delete().eq('post_id', _postId).eq('user_id', _uid);
      } else {
        await q.insert({'post_id': _postId, 'user_id': _uid});
      }
      if (mounted) setState(() {
        _liked = !_liked;
        _likes += _liked ? 1 : -1;
        widget.post['like_count'] = _likes;
      });
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.exploreLikeFailed)));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _openComments() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PostCommentsScreen(postId: _postId),
    ));
    if (mounted) {
      try {
        final rows = await AuthService.client.from('post_comments')
          .select('id').eq('post_id', _postId);
        if (mounted) setState(() => _comments = rows.length);
      } catch (_) {}
    }
  }

  Future<void> _sharePost() async {
    final choice = await showModalBottomSheet<String>(
      context: context, showDragHandle: true, useSafeArea: true,
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.all(16), child: Text(_t.exploreSharePost,
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900))),
        ListTile(leading: const Icon(Icons.send_rounded),
          title: Text(_t.exploreSendToUsers),
          onTap: () => Navigator.pop(ctx, 'internal')),
        ListTile(leading: const Icon(Icons.link_rounded), title: Text(_t.exploreCopyPostLink),
          onTap: () => Navigator.pop(ctx, 'copy')),
        ListTile(leading: const Icon(Icons.ios_share_rounded), title: Text(_t.exploreShareExternal),
          onTap: () => Navigator.pop(ctx, 'external')),
      ])),
    );
    if (!mounted || choice == null) return;
    final link = Uri(scheme: 'homagram', host: 'post', path: '/$_postId');
    if (choice == 'copy') {
      await Clipboard.setData(ClipboardData(text: link.toString()));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.explorePostCopied)));
    } else if (choice == 'external') {
      await SharePlus.instance.share(ShareParams(
        text: _t.exploreShareText(link.toString()), subject: _t.exploreSharePost));
    } else {
      await _shareToUsers();
    }
  }

  Future<void> _shareToUsers() async {
    final controller = TextEditingController();
    List<Map<String, dynamic>> users = [];
    bool loading = false;
    String? error;
    final selected = <String, Map<String, dynamic>>{};
    await showModalBottomSheet<void>(
      context: context, isScrollControlled: true, useSafeArea: true, showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        Future<void> search(String value) async {
          final term = value.trim();
          if (term.length < 2) { setSheet(() { users = []; error = null; }); return; }
          setSheet(() => loading = true);
          try {
            final c = AuthService.client;
            final byName = await c.from('profiles').select('id,username,display_name,avatar_path')
              .neq('id', _uid).ilike('display_name', '%$term%').limit(15);
            final byUser = await c.from('profiles').select('id,username,display_name,avatar_path')
              .neq('id', _uid).ilike('username', '%$term%').limit(15);
            final merged = <String, Map<String,dynamic>>{};
            for (final u in [...byName, ...byUser]) { merged[u['id'] as String] = Map<String,dynamic>.from(u); }
            final results = merged.values.toList();
            await Future.wait(results.map((user) async {
              final path = user['avatar_path'] as String?;
              if (path == null || path.isEmpty) return;
              try {
                user['avatar_url'] = await c.storage.from('avatars').createSignedUrl(path, 1800);
              } catch (_) {
                user['avatar_url'] = null;
              }
            }));
            setSheet(() { users = results; loading = false; error = null; });
          } catch (_) { setSheet(() { loading = false; error = _t.exploreSearchUsersFailed; }); }
        }
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: SizedBox(height: MediaQuery.sizeOf(ctx).height * .68,
            child: Column(children: [
              Padding(padding: const EdgeInsets.all(14), child: Text(_t.exploreSelectRecipients,
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17))),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(controller: controller, onChanged: search,
                  decoration: InputDecoration(prefixIcon: const Icon(Icons.search),
                    hintText: _t.exploreSearchUsersHint))),
              Expanded(child: loading ? const Center(child: CircularProgressIndicator())
                : error != null ? Center(child: Text(error!))
                : users.isEmpty ? Center(child: Text(_t.exploreSearchUsersPrompt))
                : ListView.builder(itemCount: users.length, itemBuilder: (_, i) {
                    final u = users[i]; final id = u['id'] as String;
                    final name = (u['display_name'] as String?)?.trim();
                    return CheckboxListTile(value: selected.containsKey(id),
                      secondary: CircleAvatar(
                        backgroundColor: Theme.of(ctx).colorScheme.primaryContainer,
                        backgroundImage: u['avatar_url'] is String
                            ? NetworkImage(u['avatar_url'] as String)
                            : null,
                        child: u['avatar_url'] is String
                            ? null : const Icon(Icons.person_outline_rounded),
                      ),
                      title: Text(name?.isNotEmpty == true ? name! : '@${u['username']}'),
                      subtitle: Text('@${u['username']}'),
                      onChanged: (v) => setSheet(() {
                        if (v == true) { selected[id] = u; } else { selected.remove(id); }
                      }));
                  })),
              SafeArea(top: false, child: Padding(padding: const EdgeInsets.all(14),
                child: SizedBox(width: double.infinity, child: FilledButton.icon(
                  onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx),
                  icon: const Icon(Icons.send), label: Text(_t.exploreSendToCount(selected.length)))))),
            ]),
          ),
        );
      }),
    );
    controller.dispose();
    if (selected.isEmpty) return;
    var sent = 0;
    for (final user in selected.values) {
      try {
        final conversation = await MessagingService.createDirectConversation(user['id'] as String);
        await MessagingService.sendTextMessage(conversation,
          'HOMAGRAM_POST:$_postId\\n${_t.exploreSharePostMessage}');
        sent++;
      } catch (_) {}
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(sent == 0 ? _t.explorePostSendFailed : _t.explorePostSentCount(sent))));
  }

  Future<void> _postMenu() async {
    final choice = await showModalBottomSheet<String>(context: context, showDragHandle: true,
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: Icon(_saved ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined),
          title: Text(_saved ? _t.exploreUnsavePost : _t.exploreSavePost),
          onTap: () => Navigator.pop(ctx, 'save')),
        ListTile(leading: Icon(_reposted ? Icons.repeat_on : Icons.repeat),
          title: Text(_reposted ? _t.exploreUndoRepost : _t.exploreRepost),
          onTap: () => Navigator.pop(ctx, 'repost')),
        ListTile(leading: const Icon(Icons.ios_share_outlined), title: Text(_t.exploreSendPost),
          onTap: () => Navigator.pop(ctx, 'share')),
        if (widget.post['author_id'] != _uid)
          ListTile(leading: const Icon(Icons.flag_outlined), title: Text(_t.exploreReportPost),
            onTap: () => Navigator.pop(ctx, 'report')),
      ])));
    if (choice == null || !mounted) return;
    if (choice == 'share') { await _sharePost(); return; }
    if (choice == 'save' || choice == 'repost') {
      final table = choice == 'save' ? 'saved_posts' : 'post_reposts';
      final current = choice == 'save' ? _saved : _reposted;
      try {
        final q = AuthService.client.from(table);
        if (current) { await q.delete().eq('post_id', _postId).eq('user_id', _uid); }
        else { await q.insert({'post_id': _postId, 'user_id': _uid}); }
        if (mounted) setState(() {
          if (choice == 'save') { _saved = !current; } else { _reposted = !current; }
        });
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_t.exploreActionFailed)));
      }
      return;
    }
    if (choice == 'report') {
      final reason = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
        title: Text(_t.exploreReportPost),
        content: Text(_t.exploreReportConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t.exploreCancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'other'), child: Text(_t.exploreSubmitReport)),
        ],
      ));
      if (reason != null) {
        try {
          await AuthService.client.from('post_reports').insert({
            'post_id': _postId, 'reporter_id': _uid, 'reason': reason,
          });
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_t.exploreReportSuccess)));
        } catch (_) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_t.exploreReportFailed)));
        }
      }
    }
  }

  @override
  void didUpdateWidget(covariant _ExplorePostPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive && _videoReady) {
      if (widget.isActive) {
        _video?.play();
      } else {
        _video?.pause();
      }
    }
  }

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final isVideo = post['media_type'] == 'video';
    final mediaUrl = (post['media_url'] as String?) ?? (post['cover_url'] as String?);
    final author = (post['author_display_name'] as String?)?.trim();
    final username = post['author_username'] as String? ?? '';
    final caption = post['caption'] as String? ?? '';
    return Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: Colors.black),
      if (isVideo && _videoReady && _video != null)
        Center(child: AspectRatio(
          aspectRatio: _video!.value.aspectRatio,
          child: VideoPlayer(_video!),
        ))
      else if (mediaUrl != null)
        Center(child: Image.network(mediaUrl, fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const Icon(Icons.image_not_supported_outlined,
            color: Colors.white54, size: 54)))
      else
        Center(child: Padding(
          padding: const EdgeInsets.all(30),
          child: Text(caption.isEmpty ? 'HomaGram' : caption,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 22)),
        )),
      if (isVideo)
        Positioned(
          right: 18, bottom: 170,
          child: Column(children: [
            IconButton(
              onPressed: () {
                if (_video == null || !_videoReady) return;
                setState(() {
                  _video!.value.isPlaying ? _video!.pause() : _video!.play();
                });
              },
              icon: Icon((_video?.value.isPlaying ?? false)
                ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded,
                color: Colors.white, size: 38),
            ),
            IconButton(
              onPressed: () {
                setState(() => _muted = !_muted);
                _video?.setVolume(_muted ? 0 : 1);
              },
              icon: Icon(_muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                color: Colors.white),
            ),
          ]),
        ),
      Positioned(
        left: 18, right: 72, bottom: 34,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            GestureDetector(
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => PublicProfileScreen(userId: widget.post['author_id'] as String))),
              child: CircleAvatar(
                radius: 18,
                backgroundColor: Colors.white24,
                backgroundImage: (post['avatar_url'] as String?)?.isNotEmpty == true
                    ? NetworkImage(post['avatar_url'] as String)
                    : null,
                child: (post['avatar_url'] as String?)?.isNotEmpty == true
                    ? null : const Icon(Icons.person_outline_rounded, color: Colors.white, size: 19),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(child: GestureDetector(
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => PublicProfileScreen(userId: widget.post['author_id'] as String))),
              child: Row(children: [
                Flexible(child: Text(author?.isNotEmpty == true ? author! : '@$username',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 16))),
                const SizedBox(width: 5),
                HomaGramVerifiedBadge(userId: widget.post['author_id'] as String?, size: 16),
              ]),
            )),
            IconButton(onPressed: _postMenu,
              icon: const Icon(Icons.more_horiz_rounded, color: Colors.white),
              style: IconButton.styleFrom(backgroundColor: Colors.black45)),
          ]),
          if (caption.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(caption, maxLines: 5, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.5)),
          ],
        ]),
      ),
      Positioned(
        right: 12, bottom: 34,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _actionButton(
            icon: _liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            label: '$_likes', color: _liked ? Colors.redAccent : Colors.white,
            onTap: _busy ? null : _toggleLike),
          const SizedBox(height: 14),
          _actionButton(icon: Icons.mode_comment_outlined, label: '$_comments',
            onTap: _openComments),
          const SizedBox(height: 14),
          _actionButton(icon: Icons.send_outlined, label: _t.exploreSendAction,
            onTap: _sharePost),
        ]),
      ),
      if (isVideo && !_videoReady)
        const Center(child: CircularProgressIndicator(color: Colors.white)),
    ]);
  }

  Widget _actionButton({required IconData icon, required String label,
    required VoidCallback? onTap, Color color = Colors.white}) =>
    Column(mainAxisSize: MainAxisSize.min, children: [
      IconButton(onPressed: onTap, icon: Icon(icon, color: color, size: 29),
        style: IconButton.styleFrom(backgroundColor: Colors.black45)),
      Text(label, style: const TextStyle(color: Colors.white, fontSize: 11,
        fontWeight: FontWeight.w700, shadows: [Shadow(color: Colors.black, blurRadius: 5)])),
    ]);
}


class _ExploreSuggestionsEntry extends StatelessWidget {
  const _ExploreSuggestionsEntry({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.centerRight,
              end: Alignment.centerLeft,
              colors: [Color(0xFF173B52), Color(0xFF25306B), Color(0xFF49317D)],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .5)),
            boxShadow: [
              BoxShadow(color: const Color(0xFF273D72).withValues(alpha: .16),
                blurRadius: 18, offset: const Offset(0, 7)),
            ],
          ),
          child: Row(children: [
            Container(
              width: 46, height: 46,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(15),
              ),
              padding: const EdgeInsets.all(7),
              child: Image.network(
                'https://img.icons8.com/fluency/96/conference-call.png',
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Icon(Icons.auto_awesome_rounded,
                  color: Color(0xFF8DE9DA), size: 29),
              ),
            ),
            const SizedBox(width: 13),
            const Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('پیشنهادهای ویژه برای شما',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15)),
                SizedBox(height: 3),
                Text('پیدا کردن حساب‌های جذاب برای دنبال‌کردن',
                  style: TextStyle(color: Colors.white70, fontSize: 11)),
              ],
            )),
            const Icon(Icons.arrow_forward_ios_rounded, color: Colors.white, size: 17),
          ]),
        ),
      ),
    );
  }
}

class _ExploreFollowSuggestionsSheet extends StatefulWidget {
  const _ExploreFollowSuggestionsSheet();

  @override
  State<_ExploreFollowSuggestionsSheet> createState() => _ExploreFollowSuggestionsSheetState();
}

class _ExploreFollowSuggestionsSheetState extends State<_ExploreFollowSuggestionsSheet> {
  List<Map<String, dynamic>> _users = [];
  final Set<String> _followingNow = {};
  bool _loading = true;
  String? _error;
  String? _busyId;
  int _filter = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() { _loading = true; _error = null; });
    try {
      final client = AuthService.client;
      final me = client.auth.currentUser!.id;
      final followingRows = await client.from('user_follows')
          .select('following_id').eq('follower_id', me);
      final followedIds = followingRows.map<String>((row) => row['following_id'] as String).toSet();
      final profiles = await client.from('profiles')
          .select('id,username,display_name,avatar_path,is_verified,created_at')
          .neq('id', me)
          .order('is_verified', ascending: false)
          .order('created_at', ascending: false)
          .limit(120);
      final candidates = profiles.map((row) => Map<String, dynamic>.from(row))
          .where((user) => !followedIds.contains(user['id'] as String))
          .toList();
      final ids = candidates.map<String>((user) => user['id'] as String).toList();

      final followerCounts = <String, int>{};
      final activityCounts = <String, int>{};
      final mutualConnectionCounts = <String, int>{};
      final commonInterestCounts = <String, int>{};
      if (ids.isNotEmpty) {
        final edges = await client.from('user_follows')
            .select('following_id').inFilter('following_id', ids);
        for (final edge in edges) {
          final id = edge['following_id'] as String;
          followerCounts[id] = (followerCounts[id] ?? 0) + 1;
        }
        if (followedIds.isNotEmpty) {
          final sharedEdges = await client.from('user_follows')
              .select('following_id')
              .inFilter('follower_id', followedIds.toList())
              .inFilter('following_id', ids)
              .limit(3000);
          for (final edge in sharedEdges) {
            final id = edge['following_id'] as String;
            mutualConnectionCounts[id] = (mutualConnectionCounts[id] ?? 0) + 1;
          }
        }
        final since = DateTime.now().toUtc().subtract(const Duration(days: 30));
        final recentPosts = await client.from('posts')
            .select('author_id,caption').inFilter('author_id', ids)
            .gte('created_at', since.toIso8601String())
            .eq('is_public', true).limit(2000);
        final myPosts = await client.from('posts')
            .select('caption').eq('author_id', me)
            .gte('created_at', since.toIso8601String())
            .eq('is_public', true).limit(300);
        final tagPattern = RegExp(r'#[\p{L}\p{N}_]{2,}', unicode: true);
        final myTags = <String>{};
        for (final post in myPosts) {
          final caption = post['caption'] as String? ?? '';
          myTags.addAll(tagPattern.allMatches(caption).map((m) => m.group(0)!.toLowerCase()));
        }
        for (final post in recentPosts) {
          final id = post['author_id'] as String;
          activityCounts[id] = (activityCounts[id] ?? 0) + 1;
          final caption = post['caption'] as String? ?? '';
          final tags = tagPattern.allMatches(caption).map((m) => m.group(0)!.toLowerCase()).toSet();
          commonInterestCounts[id] = (commonInterestCounts[id] ?? 0) + tags.intersection(myTags).length;
        }
      }

      await Future.wait(candidates.map((user) async {
        final id = user['id'] as String;
        user['follower_count'] = followerCounts[id] ?? 0;
        user['activity_count'] = activityCounts[id] ?? 0;
        user['mutual_connection_count'] = mutualConnectionCounts[id] ?? 0;
        user['common_interest_count'] = commonInterestCounts[id] ?? 0;
        final path = user['avatar_path'] as String?;
        if (path == null || path.isEmpty) return;
        try {
          user['avatar_url'] = await client.storage.from('avatars').createSignedUrl(path, 1800);
        } catch (_) {
          user['avatar_url'] = null;
        }
      }));

      candidates.sort((a, b) {
        final scoreA = ((a['mutual_connection_count'] as int) * 100000) +
            ((a['common_interest_count'] as int) * 12000) +
            ((a['is_verified'] == true ? 1 : 0) * 1000) +
            ((a['activity_count'] as int) * 100);
        final scoreB = ((b['mutual_connection_count'] as int) * 100000) +
            ((b['common_interest_count'] as int) * 12000) +
            ((b['is_verified'] == true ? 1 : 0) * 1000) +
            ((b['activity_count'] as int) * 100);
        return scoreB.compareTo(scoreA);
      });
      if (!mounted) return;
      setState(() {
        _users = candidates;
        _followingNow
          ..clear()
          ..addAll(followedIds);
        _loading = false;
      });
    } catch (error) {
      debugPrint('Explore suggestions load failed: $error');
      if (mounted) setState(() { _loading = false; _error = 'دریافت پیشنهادها با مشکل مواجه شد.'; });
    }
  }

  List<Map<String, dynamic>> get _filteredUsers {
    final users = _users.where((user) {
      if (_filter == 1) return (user['mutual_connection_count'] as int? ?? 0) > 0;
      if (_filter == 2) return (user['common_interest_count'] as int? ?? 0) > 0;
      return true;
    }).toList();
    users.sort((a, b) {
      final key = _filter == 1 ? 'mutual_connection_count'
          : _filter == 2 ? 'common_interest_count' : 'activity_count';
      return ((b[key] as int?) ?? 0).compareTo((a[key] as int?) ?? 0);
    });
    return users;
  }

  Widget _suggestionFilterChip(String label, int value, IconData icon) {
    final selected = _filter == value;
    return Expanded(child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() => _filter = value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? HomaGramTheme.turquoise.withValues(alpha: .16)
              : Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? HomaGramTheme.turquoise
              : Theme.of(context).dividerColor.withValues(alpha: .25)),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 15, color: selected ? HomaGramTheme.turquoise : null),
          const SizedBox(width: 4),
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, fontWeight: selected ? FontWeight.w900 : FontWeight.w600))),
        ]),
      ),
    ));
  }

  Widget _reasonPill(IconData icon, String label) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
    decoration: BoxDecoration(
      color: HomaGramTheme.turquoise.withValues(alpha: .10),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 11, color: HomaGramTheme.turquoise),
      const SizedBox(width: 3),
      Text(label, style: const TextStyle(fontSize: 9, color: HomaGramTheme.turquoise,
        fontWeight: FontWeight.w700)),
    ]),
  );

  Future<void> _follow(String userId) async {
    if (_busyId != null) return;
    setState(() => _busyId = userId);
    try {
      final me = AuthService.client.auth.currentUser!.id;
      await AuthService.client.from('user_follows').insert({
        'follower_id': me,
        'following_id': userId,
      });
      if (!mounted) return;
      setState(() {
        _followingNow.add(userId);
        _users.removeWhere((user) => user['id'] == userId);
        _busyId = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('اکنون این حساب را دنبال می‌کنید.')),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _busyId = null);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('دنبال‌کردن حساب انجام نشد؛ دوباره تلاش کنید.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .86,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
          child: Row(children: [
            Container(
              width: 43, height: 43,
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [Color(0xFF27B6A8), Color(0xFF5364D9)]),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.auto_awesome_rounded, color: Colors.white),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('پیشنهادهای دنبال‌کردن',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              SizedBox(height: 3),
              Text('حساب‌های تأییدشده، پرمخاطب و فعال',
                style: TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
            ])),
            IconButton(onPressed: _loading ? null : _load,
              tooltip: 'به‌روزرسانی پیشنهادها', icon: const Icon(Icons.refresh_rounded)),
          ]),
        ),
        Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: .07),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: colors.primary.withValues(alpha: .12)),
          ),
          child: const Row(children: [
            Icon(Icons.tips_and_updates_outlined, size: 20, color: HomaGramTheme.turquoise),
            SizedBox(width: 9),
            Expanded(child: Text(
              'پیشنهادها با توجه به تأیید حساب، تعداد دنبال‌کنندگان و فعالیت ۳۰ روز اخیر مرتب شده‌اند.',
              style: TextStyle(fontSize: 11, height: 1.5),
            )),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(children: [
            _suggestionFilterChip('هوشمند', 0, Icons.auto_awesome_rounded),
            const SizedBox(width: 7),
            _suggestionFilterChip('ارتباطات مشترک', 1, Icons.people_alt_outlined),
            const SizedBox(width: 7),
            _suggestionFilterChip('علایق مشترک', 2, Icons.interests_outlined),
          ]),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 10),
                      FilledButton.icon(onPressed: _load,
                        icon: const Icon(Icons.refresh_rounded), label: const Text('تلاش دوباره')),
                    ]))
                  : _users.isEmpty
                      ? const Center(child: Padding(
                          padding: EdgeInsets.all(28),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.people_outline_rounded, size: 48, color: HomaGramTheme.turquoise),
                            SizedBox(height: 12),
                            Text('فعلاً پیشنهاد تازه‌ای نداریم.',
                              style: TextStyle(fontWeight: FontWeight.w800)),
                            SizedBox(height: 5),
                            Text('بعداً دوباره سر بزنید.', style: TextStyle(color: Color(0xFF8490A4))),
                          ]),
                        ))
                      : _filteredUsers.isEmpty
                          ? const Center(child: Text('برای این فیلتر هنوز پیشنهادی پیدا نشد.'))
                          : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
                          itemCount: _filteredUsers.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final user = _filteredUsers[index];
                            final id = user['id'] as String;
                            final name = (user['display_name'] as String?)?.trim();
                            final username = user['username'] as String? ?? '';
                            final avatar = user['avatar_url'] as String?;
                            final verified = user['is_verified'] == true;
                            final followers = user['follower_count'] as int? ?? 0;
                            final activity = user['activity_count'] as int? ?? 0;
                            final busy = _busyId == id;
                            return Material(
                              color: colors.surfaceContainerHighest.withValues(alpha: .48),
                              borderRadius: BorderRadius.circular(18),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(18),
                                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                                  builder: (_) => PublicProfileScreen(userId: id))),
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Row(children: [
                                    CircleAvatar(
                                      radius: 27,
                                      backgroundColor: HomaGramTheme.turquoise.withValues(alpha: .13),
                                      backgroundImage: avatar == null ? null : NetworkImage(avatar),
                                      child: avatar == null
                                          ? Text(username.isEmpty ? '?' : username[0].toUpperCase(),
                                              style: const TextStyle(fontWeight: FontWeight.w900))
                                          : null,
                                    ),
                                    const SizedBox(width: 11),
                                    Expanded(child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(children: [
                                          Flexible(child: Text(
                                            name?.isNotEmpty == true ? name! : '@$username',
                                            maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontWeight: FontWeight.w900))),
                                          if (verified) ...[
                                            const SizedBox(width: 4),
                                            const Icon(Icons.verified_rounded,
                                              size: 16, color: Color(0xFF36BFC0)),
                                          ],
                                        ]),
                                        const SizedBox(height: 3),
                                        Text('@$username', textDirection: TextDirection.ltr,
                                          style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant)),
                                        const SizedBox(height: 5),
                                        Wrap(spacing: 7, runSpacing: 4, children: [
                                          Text('$followers دنبال‌کننده',
                                            style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant)),
                                          Text('$activity فعالیت اخیر',
                                            style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant)),
                                          if ((user['mutual_connection_count'] as int? ?? 0) > 0)
                                            _reasonPill(Icons.people_alt_outlined,
                                              '${user['mutual_connection_count']} ارتباط مشترک'),
                                          if ((user['common_interest_count'] as int? ?? 0) > 0)
                                            _reasonPill(Icons.interests_outlined,
                                              '${user['common_interest_count']} هشتگ مشترک'),
                                        ]),
                                      ],
                                    )),
                                    const SizedBox(width: 8),
                                    SizedBox(
                                      height: 38,
                                      child: FilledButton(
                                        onPressed: busy ? null : () => _follow(id),
                                        style: FilledButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(horizontal: 13),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        child: busy
                                            ? const SizedBox(width: 16, height: 16,
                                                child: CircularProgressIndicator(strokeWidth: 2))
                                            : const Text('دنبال کردن', style: TextStyle(fontSize: 11)),
                                      ),
                                    ),
                                  ]),
                                ),
                              ),
                            );
                          },
                        ),
        ),
      ]),
    );
  }
}
