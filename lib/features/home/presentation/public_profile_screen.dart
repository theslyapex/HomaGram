import 'dart:async';
import 'package:homagram/app/presentation/homagram_branding.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/theme/app_theme.dart';
import '../../auth/data/auth_service.dart';
import '../../auth/presentation/profile_home_screen.dart';
import '../../messaging/data/messaging_service.dart';
import '../../messaging/presentation/chat_screen.dart';
import 'story_highlights.dart';
import 'stories_screen.dart' show StoryViewerScreen;
import '../data/story_service.dart';
import 'feed_screen.dart' show PostCard;
import 'saved_posts_screen.dart';
import 'reels_screen.dart';
import '../../../core/utils/persian_date.dart';
import '../../../l10n/generated/app_localizations.dart';

class PublicProfileScreen extends StatefulWidget {
  const PublicProfileScreen({required this.userId, super.key});
  final String userId;

  @override
  State<PublicProfileScreen> createState() => _PublicProfileScreenState();
}

class _PublicProfileScreenState extends State<PublicProfileScreen> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  bool _loading = true;
  bool _following = false;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _profile;
  String? _avatarUrl;
  List<Map<String, dynamic>> _activeStories = [];
  List<Map<String, dynamic>> _posts = [];
  List<Map<String, dynamic>> _repostPosts = [];
  int _followers = 0;
  int _followingCount = 0;
  int _reposts = 0;
  int _section = 0;
  int _visitorCount = 0;
  bool _visitorsEnabled = true;
  Timer? _profileRefreshTimer;
  final ScrollController _profileScrollController = ScrollController();
  bool _refreshInProgress = false;
  List<Map<String, dynamic>> _visitors = [];
  List<Map<String, dynamic>> _suggestedUsers = [];

  String get _myId => AuthService.client.auth.currentUser!.id;
  bool get _isMe => _myId == widget.userId;

  @override
  void initState() {
    super.initState();
    _load();
    // Keep the signed-in user's own profile fresh without requiring a manual
    // pull-to-refresh. Public profiles are not polled to avoid extra traffic.
    if (_isMe) {
      _profileRefreshTimer = Timer.periodic(
        const Duration(seconds: 20),
        (_) {
          if (mounted && !_loading && !_refreshInProgress) {
            _load(silent: true);
          }
        },
      );
    }
  }

  @override
  void dispose() {
    _profileRefreshTimer?.cancel();
    _profileScrollController.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (_refreshInProgress) return;
    _refreshInProgress = true;
    final previousScrollOffset = _profileScrollController.hasClients
        ? _profileScrollController.offset
        : 0.0;
    if (mounted) {
      setState(() {
        if (!silent) _loading = true;
        _error = null;
      });
    }
    try {
      final client = AuthService.client;

      // These requests do not depend on one another. Start them together so
      // profile rendering is not delayed by stories or view tracking.
      final initial = await Future.wait<dynamic>([
        client.from('profiles')
            .select('id,username,display_name,bio,avatar_path,created_at,social_links')
            .eq('id', widget.userId).single(),
        client.rpc(
          'get_public_profile_birthday',
          params: {'p_profile_id': widget.userId},
        ),
        StoryService.loadActiveStoriesForUser(widget.userId),
        if (!_isMe)
          client.from('profile_views').upsert({
            'profile_id': widget.userId,
            'viewer_id': _myId,
            'viewed_at': DateTime.now().toUtc().toIso8601String(),
          }, onConflict: 'profile_id,viewer_id')
        else
          Future<void>.value(),
      ]);
      final profile = Map<String, dynamic>.from(initial[0] as Map);
      profile['public_birth_date'] = initial[1];
      final activeStories = List<Map<String, dynamic>>.from(initial[2] as List);

      // Profile counters, posts, follow state and visitor settings are also
      // independent and can be fetched in one concurrent batch.
      final core = await Future.wait<dynamic>([
        client.from('user_follows').select('follower_id')
            .eq('following_id', widget.userId),
        client.from('user_follows').select('following_id')
            .eq('follower_id', widget.userId),
        client.from('post_reposts').select('post_id')
            .eq('user_id', widget.userId),
        client.from('posts')
            .select('id,author_id,author_username,author_display_name,caption,media_path,media_type,cover_path,created_at,is_reel')
            .eq('author_id', widget.userId)
            .order('created_at', ascending: false).limit(60),
        client.from('user_follows').select('following_id')
            .eq('follower_id', _myId).eq('following_id', widget.userId).maybeSingle(),
        client.from('user_follows').select('following_id')
            .eq('follower_id', _myId),
        if (_isMe)
          client.from('account_settings')
              .select('show_profile_visitors')
              .eq('user_id', _myId).maybeSingle()
        else
          Future<Map<String, dynamic>?>.value(null),
      ]);

      final followers = core[0] as List;
      final following = core[1] as List;
      final reposts = core[2] as List;
      final postRows = core[3] as List;
      final myFollow = core[4];
      final settings = core[6] as Map<String, dynamic>?;
      final followedIds = (core[5] as List)
          .map<String>((row) => row['following_id'] as String).toSet();
      final suggestionIds = !_isMe
          ? followers.map<String>((row) => row['follower_id'] as String)
              .where((id) => id != _myId && id != widget.userId && !followedIds.contains(id))
              .toSet().take(12).toList()
          : <String>[];
      final repostIds = reposts.map((r) => r['post_id'] as String).toList();
      final visitorsEnabled = _isMe
          ? (settings?['show_profile_visitors'] as bool? ?? true)
          : true;

      // Repost details and visitor records can load alongside author profiles.
      final followUp = await Future.wait<dynamic>([
        repostIds.isEmpty
            ? Future<List<dynamic>>.value(<dynamic>[])
            : client.from('posts')
                .select('id,author_id,author_username,author_display_name,caption,media_path,media_type,cover_path,created_at')
                .inFilter('id', repostIds)
                .order('created_at', ascending: false),
        if (_isMe && visitorsEnabled)
          client.from('profile_views')
              .select('viewer_id,viewed_at')
              .eq('profile_id', _myId)
              .order('viewed_at', ascending: false)
              .limit(100)
        else
          Future<List<dynamic>>.value(<dynamic>[]),
      ]);
      final repostRows = followUp[0] as List;
      final visitRows = followUp[1] as List;
      final visitorIds = visitRows.map<String>((r) => r['viewer_id'] as String).toList();

      final authorIds = <String>{
        ...postRows.map((row) => row['author_id'] as String),
        ...repostRows.map((row) => row['author_id'] as String),
      };
      final related = await Future.wait<dynamic>([
        authorIds.isEmpty
            ? Future<List<dynamic>>.value(<dynamic>[])
            : client.from('profiles')
                .select('id,avatar_path')
                .inFilter('id', authorIds.toList()),
        visitorIds.isEmpty
            ? Future<List<dynamic>>.value(<dynamic>[])
            : client.from('profiles')
                .select('id,username,display_name,avatar_path')
                .inFilter('id', visitorIds),
        suggestionIds.isEmpty
            ? Future<List<dynamic>>.value(<dynamic>[])
            : client.from('profiles')
                .select('id,username,display_name,avatar_path')
                .inFilter('id', suggestionIds),
      ]);
      final authorProfiles = related[0] as List;
      final visitorRows = related[1] as List;
      final suggestedRows = related[2] as List;

      final authorAvatarUrls = <String, String>{};
      final byId = {
        for (final p in visitorRows)
          p['id'] as String: Map<String, dynamic>.from(p),
      };
      final avatarTasks = <Future<void>>[];
      final avatarPath = profile['avatar_path'] as String?;
      if (avatarPath != null && avatarPath.isNotEmpty) {
        avatarTasks.add(client.storage.from('avatars')
            .createSignedUrl(avatarPath, 3600)
            .then<void>((url) { authorAvatarUrls[widget.userId] = url; })
            .catchError((_) {}));
      }
      for (final authorProfile in authorProfiles) {
        final path = authorProfile['avatar_path'] as String?;
        if (path == null || path.isEmpty) continue;
        avatarTasks.add(client.storage.from('avatars')
            .createSignedUrl(path, 3600)
            .then<void>((url) {
              authorAvatarUrls[authorProfile['id'] as String] = url;
            }).catchError((_) {}));
      }
      final suggestedUsers = suggestedRows
          .map<Map<String, dynamic>>((row) => Map<String, dynamic>.from(row))
          .toList();
      for (final user in suggestedUsers) {
        final path = user['avatar_path'] as String?;
        if (path == null || path.isEmpty) continue;
        avatarTasks.add(client.storage.from('avatars').createSignedUrl(path, 1800)
            .then<void>((url) { user['avatar_url'] = url; })
            .catchError((_) {}));
      }
      for (final visitor in byId.values) {
        final path = visitor['avatar_path'] as String?;
        if (path == null || path.isEmpty) continue;
        avatarTasks.add(client.storage.from('avatars')
            .createSignedUrl(path, 1800)
            .then<void>((url) { visitor['avatar_url'] = url; })
            .catchError((_) {}));
      }
      await Future.wait(avatarTasks);

      final visitorProfiles = visitRows.map((r) {
        final p = byId[r['viewer_id'] as String];
        if (p == null) return null;
        return <String, dynamic>{
          ...Map<String, dynamic>.from(p),
          'viewed_at': r['viewed_at'],
        };
      }).whereType<Map<String, dynamic>>().toList();

      Future<Map<String, dynamic>> resolvePostMedia(dynamic row) async {
        final post = Map<String, dynamic>.from(row);
        post['author_avatar_url'] = authorAvatarUrls[post['author_id']];
        final path = post['media_path'] as String?;
        final coverPath = post['cover_path'] as String?;
        final tasks = <Future<void>>[];
        if (path != null && path.isNotEmpty) {
          tasks.add(client.storage.from('post-media').createSignedUrl(path, 3600)
              .then<void>((url) { post['media_url'] = url; })
              .catchError((_) {}));
        }
        if (coverPath != null && coverPath.isNotEmpty) {
          tasks.add(client.storage.from('post-media').createSignedUrl(coverPath, 3600)
              .then<void>((url) { post['cover_url'] = url; })
              .catchError((_) {}));
        }
        await Future.wait(tasks);
        return post;
      }

      final resolved = await Future.wait([
        ...postRows.map(resolvePostMedia),
        ...repostRows.map(resolvePostMedia),
      ]);
      final posts = resolved.take(postRows.length).toList();
      final repostPostList = resolved.skip(postRows.length).toList();
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _avatarUrl = authorAvatarUrls[widget.userId];
        _activeStories = activeStories;
        _followers = followers.length;
        _followingCount = following.length;
        _reposts = reposts.length;
        _visitorsEnabled = visitorsEnabled;
        _visitors = visitorProfiles;
        _visitorCount = visitorProfiles.length;
        _suggestedUsers = suggestedUsers;
        _posts = posts;
        _repostPosts = repostPostList;
        _following = myFollow != null;
        _loading = false;
      });
      if (silent) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_profileScrollController.hasClients) return;
          final position = _profileScrollController.position;
          _profileScrollController.jumpTo(
            previousScrollOffset.clamp(0.0, position.maxScrollExtent).toDouble(),
          );
        });
      }
    } catch (error) {
      debugPrint('HomaGram profile load failed: $error');
      if (mounted && !silent) setState(() {
        _loading = false;
        _error = _t.publicProfileLoadFailed;
      });
    } finally {
      _refreshInProgress = false;
    }
  }

  void _openActiveStories() {
    if (_activeStories.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => StoryViewerScreen(stories: _activeStories),
    ));
  }

  Future<void> _editProfile() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const ProfileHomeScreen(),
    ));
    if (mounted) await _load();
  }

  Future<void> _toggleFollow() async {
    if (_busy || _isMe) return;
    setState(() => _busy = true);
    try {
      final client = AuthService.client;
      if (_following) {
        await client.from('user_follows').delete()
            .eq('follower_id', _myId).eq('following_id', widget.userId);
        setState(() { _following = false; if (_followers > 0) _followers--; });
      } else {
        await client.from('user_follows').insert({
          'follower_id': _myId, 'following_id': widget.userId,
        });
        setState(() { _following = true; _followers++; });
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.followActionFailed)),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visiblePosts = _section == 0
        ? _posts.where((post) => post['is_reel'] != true).toList()
        : _section == 1
            ? _posts.where((post) => post['is_reel'] == true).toList()
            : _repostPosts;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isMe ? _t.myProfile : _t.userProfile),
        actions: [
          if (_isMe) ...[
            HomaGramSpringPress(child: IconButton(
              tooltip: 'ذخیره‌شده‌ها',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SavedPostsScreen(),
                ),
              ),
              icon: const Icon(Icons.bookmark_border_rounded),
            )),
            HomaGramSpringPress(child: IconButton(
              tooltip: _t.editProfileSettings,
              onPressed: _editProfile,
              icon: const Icon(Icons.edit_outlined),
            )),
          ],
        ],
      ),
      body: _loading ? const Center(child: CircularProgressIndicator())
          : _error != null ? Center(child: Text(_error!, textAlign: TextAlign.center))
          : HomaGramEntrance(child: RefreshIndicator(onRefresh: _load, child: ListView(
              controller: _profileScrollController,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
              children: [
                _header(),
                const SizedBox(height: 18),
                Row(children: [
                  _stat(_t.posts, _posts.where((p) => p['is_reel'] != true).length),
                  _stat(_t.reels, _posts.where((p) => p['is_reel'] == true).length),
                  _stat(_t.follower, _followers, onTap: () => _showConnections(true)),
                  _stat(_t.following, _followingCount, onTap: () => _showConnections(false)),
                ]),
                if (!_isMe && _suggestedUsers.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  _suggestedUsersSection(),
                ],
                const SizedBox(height: 14),
                StoryHighlightsStrip(ownerId: widget.userId, isOwner: _isMe),
                if (_isMe) ...[
                  const SizedBox(height: 12),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.visibility_outlined),
                      title: Text(_t.profileVisitors),
                      subtitle: Text(_visitorsEnabled
                          ? _t.profileVisitorCount(_visitorCount)
                          : _t.profileVisitorsDisabled),
                      trailing: const Icon(Icons.chevron_left_rounded),
                      onTap: _visitorsEnabled ? _showVisitors : null,
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Row(children: [
                  Expanded(child: _sectionButton(0, Icons.grid_on_rounded, _t.posts)),
                  Expanded(child: _sectionButton(1, Icons.play_circle_outline_rounded, _t.reels)),
                  Expanded(child: _sectionButton(2, Icons.repeat_rounded, _t.repostsCount(_reposts))),
                ]),
                const SizedBox(height: 14),
                if (visiblePosts.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(30),
                    child: Text(
                      _section == 0 ? _t.noPostsYet
                          : _section == 1 ? _t.noReelsYet
                          : _t.noRepostsYet,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Color(0xFF8490A4)),
                    ),
                  )
                else
                  _profileMediaGrid(visiblePosts),
              ],
            ))),
    );
  }

  Future<void> _openSocialLink(String value) async {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return;

    try {
      // Do not gate this call with canLaunchUrl: Android package visibility
      // can make that check return false even when a browser can handle HTTPS.
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('باز کردن لینک امکان‌پذیر نیست.')),
        );
      }
    } catch (error) {
      debugPrint('HomaGram social link launch failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('باز کردن لینک با خطا مواجه شد.')),
        );
      }
    }
  }

  Widget _socialLinksSection(Map<String, dynamic> rawLinks) {
    const labels = {'instagram':'Instagram','whatsapp':'WhatsApp','telegram':'Telegram','youtube':'YouTube','discord':'Discord','stream':'Stream','website':'وب‌سایت'};
    const icons = {'instagram':'https://img.icons8.com/color/96/instagram-new--v1.png','whatsapp':'https://img.icons8.com/color/96/whatsapp--v1.png','telegram':'https://img.icons8.com/color/96/telegram-app--v1.png','youtube':'https://img.icons8.com/color/96/youtube-play.png','discord':'https://img.icons8.com/color/96/discord-logo.png','stream':'https://img.icons8.com/color/96/twitch.png','website':'https://img.icons8.com/fluency/96/domain.png'};
    final links = <MapEntry<String, String>>[];
    for (final key in ['instagram','whatsapp','telegram','youtube','discord','stream','website']) {
      final value = rawLinks[key];
      if (value is String && value.trim().isNotEmpty) {
        final uri = Uri.tryParse(value.trim());
        if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) links.add(MapEntry(key, uri.toString()));
      }
    }
    if (links.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 15), padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: .07), borderRadius: BorderRadius.circular(18), border: Border.all(color: Colors.white.withValues(alpha: .12))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('شبکه‌های اجتماعی و وب‌سایت', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13)),
        const SizedBox(height: 10),
        Wrap(spacing: 9, runSpacing: 9, children: [
          for (final entry in links) InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _openSocialLink(entry.value),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: .09), borderRadius: BorderRadius.circular(14), border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .22))),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Image.network(icons[entry.key]!, width: 23, height: 23, errorBuilder: (_, __, ___) => const Icon(Icons.link_rounded, color: Colors.white, size: 20)),
                const SizedBox(width: 7), Text(labels[entry.key]!, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 11)),
                const SizedBox(width: 5), const Icon(Icons.open_in_new_rounded, size: 12, color: Colors.white70),
              ]),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _header() {
    final p = _profile!;
    final displayName = (p['display_name'] as String?)?.trim();
    final username = p['username'] as String? ?? _t.feedUserFallback;
    final birthDate = p['public_birth_date'] as String?;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 22, 18, 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFF273B70), Color(0xFF174D60), Color(0xFF101B35)],
        ),
        border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .24)),
        boxShadow: [BoxShadow(color: HomaGramTheme.turquoise.withValues(alpha: .08),
          blurRadius: 24, offset: const Offset(0, 9))],
      ),
      child: Column(children: [
        GestureDetector(
          onTap: _activeStories.isEmpty ? null : _openActiveStories,
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: _activeStories.isNotEmpty
                  ? const LinearGradient(
                      colors: [Color(0xFFF9A13B), Color(0xFFE33D83), Color(0xFF8B55D9), Color(0xFF20B8B0)],
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                    )
                  : null,
              border: _activeStories.isEmpty
                  ? Border.all(color: const Color(0xFF63D8E7), width: 2)
                  : null,
              boxShadow: [BoxShadow(
                color: (_activeStories.isNotEmpty ? const Color(0xFFE35D9A) : const Color(0xFF63D8E7)).withValues(alpha: .22),
                blurRadius: 18,
              )],
            ),
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFF101B35)),
              child: CircleAvatar(
                radius: 45,
                backgroundColor: const Color(0x223FD6D0),
                backgroundImage: _avatarUrl == null ? null : NetworkImage(_avatarUrl!),
                child: _avatarUrl == null
                    ? const Icon(Icons.person_outline_rounded, size: 48, color: Colors.white70)
                    : null,
              ),
            ),
          ),
        ),
        const SizedBox(height: 13),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(
            displayName?.isNotEmpty == true ? displayName! : _t.homagramUser,
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900),
          )),
          const SizedBox(width: 5),
          HomaGramVerifiedBadge(userId: widget.userId, size: 19),
        ]),
        const SizedBox(height: 5),
        Text('@$username', textDirection: TextDirection.ltr,
          style: const TextStyle(color: Color(0xFFD6E8F0), fontSize: 12)),
        if (birthDate != null && birthDate.isNotEmpty) ...[
          const SizedBox(height: 11),
          Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cake_outlined, size: 15, color: Color(0xFFB9DDE8)),
            const SizedBox(width: 6),
            Text(_t.bornOn(persianDate(DateTime.parse(birthDate))),
              style: const TextStyle(color: Color(0xFFD6E8F0), fontSize: 12)),
          ]),
        ],
        if ((p['bio'] as String? ?? '').trim().isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(p['bio'] as String, textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, height: 1.8, fontSize: 12)),
        ],
        _socialLinksSection(Map<String, dynamic>.from(p['social_links'] as Map? ?? {})),
        const SizedBox(height: 17),
        if (_isMe)
          SizedBox(width: double.infinity, child: HomaGramSpringPress(child: FilledButton.icon(
            onPressed: _editProfile,
            icon: const Icon(Icons.edit_outlined),
            label: Text(_t.editProfile),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF35BDB6),
              foregroundColor: const Color(0xFF081A2A),
            ),
          )))
        else
          Row(children: [
            Expanded(child: HomaGramSpringPress(child: FilledButton(
              onPressed: _busy ? null : _toggleFollow,
              child: _busy ? const SizedBox(width: 18, height: 18,
                child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_following ? _t.followingAction : _t.follow),
            ))),
            const SizedBox(width: 9),
            Expanded(child: HomaGramSpringPress(child: OutlinedButton.icon(
              onPressed: _openMessage,
              icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
              label: Text(_t.message),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white54),
              ),
            ))),
          ]),
        Align(
          alignment: Alignment.center,
          child: TextButton.icon(
            onPressed: _shareProfile,
            icon: const Icon(Icons.ios_share_rounded, color: Colors.white70, size: 16),
            label: Text(_t.shareProfile, style: TextStyle(color: Colors.white70, fontSize: 11)),
          ),
        ),
      ]),
    );
  }

  Future<void> _followSuggestedUser(String userId) async {
    try {
      await AuthService.client.from('user_follows').insert({
        'follower_id': _myId,
        'following_id': userId,
      });
      if (mounted) {
        setState(() {
          _suggestedUsers.removeWhere((user) => user['id'] == userId);
          _followingCount++;
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('دنبال کردن این حساب انجام نشد. دوباره تلاش کنید.')),
        );
      }
    }
  }

  Widget _suggestedUsersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'پیشنهادهایی برای دنبال کردن',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
              ),
            ),
            Text(
              'پیشنهادی',
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 190,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _suggestedUsers.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final user = _suggestedUsers[index];
              final id = user['id'] as String;
              final displayName = (user['display_name'] as String?)?.trim();
              final username = user['username'] as String? ?? '';
              final avatarUrl = user['avatar_url'] as String?;
              return SizedBox(
                width: 148,
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        GestureDetector(
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => PublicProfileScreen(userId: id),
                            ),
                          ),
                          child: Column(
                            children: [
                              CircleAvatar(
                                radius: 32,
                                backgroundImage: avatarUrl == null
                                    ? null
                                    : NetworkImage(avatarUrl),
                                child: avatarUrl == null
                                    ? const Icon(Icons.person_outline_rounded, size: 30)
                                    : null,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                displayName?.isNotEmpty == true
                                    ? displayName!
                                    : '@$username',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w800),
                              ),
                              Text(
                                '@$username',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textDirection: TextDirection.ltr,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () => _followSuggestedUser(id),
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text('دنبال کردن'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _openMessage() async {
    try {
      final id = await MessagingService.createDirectConversation(widget.userId);
      if (!mounted) return;
      final name = (_profile?['display_name'] as String?)?.trim();
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ChatScreen(
          conversationId: id,
          title: name?.isNotEmpty == true ? name! : _t.privateConversation,
        ),
      ));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.startConversationFailed)),
      );
    }
  }

  Future<void> _shareProfile() async {
    final recipients = await showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context, isScrollControlled: true, useSafeArea: true,
      showDragHandle: true, builder: (_) => const _ProfileShareSheet(),
    );
    if (!mounted || recipients == null || recipients.isEmpty) return;
    var sent = 0;
    for (final recipient in recipients) {
      try {
        final conversationId = await MessagingService.createDirectConversation(recipient['id'] as String);
        await MessagingService.sendTextMessage(
          conversationId, 'HOMAGRAM_PROFILE:${widget.userId}',
        );
        sent++;
      } catch (_) {}
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(sent == 0 ? _t.feedSendFailed : _t.feedSentCount(sent))),
    );
  }

  Widget _profileMediaGrid(List<Map<String, dynamic>> items) => GridView.builder(
    shrinkWrap: true,
    physics: const NeverScrollableScrollPhysics(),
    itemCount: items.length,
    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 3,
      crossAxisSpacing: 4,
      mainAxisSpacing: 4,
    ),
    itemBuilder: (context, index) {
      final post = items[index];
      final url = post['media_url'] as String?;
      final isVideo = post['media_type'] == 'video' || post['is_reel'] == true;
      return GestureDetector(
        onTap: () => _showPost(post),
        child: Container(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: url == null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    (post['caption'] as String? ?? '').isEmpty ? _t.textPost : post['caption'] as String,
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11),
                  ),
                ))
              : Stack(fit: StackFit.expand, children: [
                  isVideo
                      ? (post['cover_url'] != null
                          ? Image.network(post['cover_url'] as String, fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => const Icon(Icons.play_circle_fill_rounded))
                          : Container(
                              color: const Color(0xFF171C2B),
                              child: const Center(child: Icon(Icons.play_circle_fill_rounded,
                                size: 38, color: Colors.white)),
                            ))
                      : Image.network(url, fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
                  if (isVideo)
                    const Positioned(right: 6, top: 6,
                      child: Icon(Icons.play_arrow_rounded, color: Colors.white)),
                ]),
        ),
      );
    },
  );

  Widget _sectionButton(int index, IconData icon, String label) {
    final selected = _section == index;
    return InkWell(
      onTap: () => setState(() => _section = index),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(
          color: selected ? HomaGramTheme.turquoise : Colors.transparent, width: 2.5,
        ))),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 19, color: selected ? HomaGramTheme.turquoise : const Color(0xFF8490A4)),
          const SizedBox(width: 7),
          Text(label, style: TextStyle(fontWeight: selected ? FontWeight.w800 : FontWeight.w600)),
        ]),
      ),
    );
  }

  Widget _stat(String label, int value, {VoidCallback? onTap}) => Expanded(
    child: InkWell(onTap: onTap, child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(children: [
        Text('$value', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
      ]),
    )),
  );

  Future<void> _showConnections(bool followers) async {
    try {
      final client = AuthService.client;
      final rows = followers
          ? await client.from('user_follows').select('follower_id').eq('following_id', widget.userId)
          : await client.from('user_follows').select('following_id').eq('follower_id', widget.userId);
      final ids = rows.map<String>((row) => (followers ? row['follower_id'] : row['following_id']) as String).toList();
      final profiles = ids.isEmpty ? <dynamic>[] : await client.from('profiles')
          .select('id,username,display_name,avatar_path').inFilter('id', ids);
      final byId = {for (final p in profiles) p['id'] as String: Map<String,dynamic>.from(p)};
      await Future.wait(byId.values.map((p) async {
        final path = p['avatar_path'] as String?;
        if (path == null || path.isEmpty) return;
        try { p['avatar_url'] = await client.storage.from('avatars').createSignedUrl(path, 1800); } catch (_) {}
      }));
      final ordered = ids.map((id) => byId[id]).whereType<Map<String, dynamic>>().toList();
      if (!mounted) return;
      await showModalBottomSheet<void>(context: context, showDragHandle: true, isScrollControlled: true,
        builder: (sheetContext) => SafeArea(child: SizedBox(
          height: MediaQuery.of(sheetContext).size.height * .72,
          child: Column(children: [
            Padding(padding: const EdgeInsets.all(16), child: Text(
              followers ? _t.followers : _t.followingList,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            Expanded(child: ordered.isEmpty
              ? Center(child: Text(_t.emptyConnections))
              : ListView.builder(itemCount: ordered.length, itemBuilder: (context, index) {
                  final p = ordered[index];
                  final avatarUrl = p['avatar_url'] as String?;
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundImage: avatarUrl == null ? null : NetworkImage(avatarUrl),
                      child: avatarUrl == null ? const Icon(Icons.person_outline) : null,
                    ),
                    title: Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(child: Text(p['display_name'] as String? ?? _t.homagramUser,
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
                      const SizedBox(width: 4),
                      HomaGramVerifiedBadge(userId: p['id'] as String?),
                    ]),
                    subtitle: Text('@${p['username'] ?? _t.feedUserFallback}'),
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.of(this.context).push(MaterialPageRoute<void>(
                        builder: (_) => PublicProfileScreen(userId: p['id'] as String)));
                    },
                  );
                })),
          ]),
        )),
      );
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t.loadConnectionsFailed)));
    }
  }

  Future<void> _showVisitors() async {
    if (!_visitorsEnabled) return;
    await showModalBottomSheet<void>(
      context: context, showDragHandle: true, isScrollControlled: true,
      builder: (sheetContext) => SafeArea(child: SizedBox(
        height: MediaQuery.of(sheetContext).size.height * .72,
        child: Column(children: [
          Padding(padding: const EdgeInsets.all(16), child: Text(_t.profileVisitors,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          Expanded(child: _visitors.isEmpty
            ? Center(child: Text(_t.noProfileVisitorsYet))
            : ListView.builder(itemCount: _visitors.length, itemBuilder: (context, index) {
                final visitor = _visitors[index];
                final date = DateTime.tryParse(visitor['viewed_at'] as String? ?? '')?.toLocal();
                return ListTile(
                  leading: CircleAvatar(
                    backgroundImage: visitor['avatar_url'] is String ? NetworkImage(visitor['avatar_url'] as String) : null,
                    child: visitor['avatar_url'] is String ? null : const Icon(Icons.person_outline),
                  ),
                  title: Text(visitor['display_name'] as String? ?? _t.homagramUser),
                  subtitle: Text('@' + (visitor['username'] as String? ?? _t.feedUserFallback) +
                    (date == null ? '' : ' · ' + persianDate(date))),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.of(this.context).push(MaterialPageRoute<void>(
                      builder: (_) => PublicProfileScreen(userId: visitor['id'] as String)));
                  },
                );
              })),
        ]),
      )),
    );
  }

  void _showPost(Map<String, dynamic> post) {
    if (post['media_type'] == 'video' || post['is_reel'] == true) {
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ReelsScreen(initialReelId: post['id'] as String),
      ));
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(_t.viewPost)),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
          children: [
            PostCard(post: post),
          ],
        ),
      ),
    ));
  }
}


class _ProfileVideo extends StatefulWidget {
  const _ProfileVideo({required this.url});
  final String url;

  @override
  State<_ProfileVideo> createState() => _ProfileVideoState();
}

class _ProfileVideoState extends State<_ProfileVideo> {
  late final VideoPlayerController _controller;
  late final Future<void> _initialized;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.networkUrl(Uri.parse(widget.url));
    _initialized = _controller.initialize();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _initialized,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const SizedBox(height: 220,
          child: Center(child: Icon(Icons.broken_image_outlined, size: 40)));
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox(height: 220,
          child: Center(child: CircularProgressIndicator()));
      }
      return GestureDetector(
        onTap: () => setState(() {
          _controller.value.isPlaying ? _controller.pause() : _controller.play();
        }),
        child: AspectRatio(
          aspectRatio: _controller.value.aspectRatio,
          child: Stack(alignment: Alignment.center, children: [
            VideoPlayer(_controller),
            if (!_controller.value.isPlaying)
              const Icon(Icons.play_circle_fill_rounded, size: 58, color: Colors.white),
          ]),
        ),
      );
    },
  );
}


class _ProfileShareSheet extends StatefulWidget {
  const _ProfileShareSheet();
  @override
  State<_ProfileShareSheet> createState() => _ProfileShareSheetState();
}

class _ProfileShareSheetState extends State<_ProfileShareSheet> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  final _controller = TextEditingController();
  final Map<String, Map<String, dynamic>> _selected = {};
  List<Map<String, dynamic>> _users = [];
  bool _loading = false;
  String? _error;
  Timer? _debounce;

  @override
  void dispose() { _debounce?.cancel(); _controller.dispose(); super.dispose(); }

  void _searchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(value));
  }

  Future<void> _search(String value) async {
    final term = value.trim();
    if (term.length < 2) { if (mounted) setState(() { _users = []; _error = null; }); return; }
    setState(() => _loading = true);
    try {
      final client = AuthService.client;
      final me = client.auth.currentUser!.id;
      final rows = await client.from('profiles')
          .select('id,username,display_name,avatar_path')
          .neq('id', me).ilike('username', '%$term%').limit(25);
      final users = rows.map((row) => Map<String,dynamic>.from(row)).toList();
      await Future.wait(users.map((user) async {
        final path = user['avatar_path'] as String?;
        if (path == null || path.isEmpty) return;
        try { user['avatar_url'] = await client.storage.from('avatars').createSignedUrl(path, 1800); } catch (_) {}
      }));
      if (mounted) setState(() { _users = users; _loading = false; _error = null; });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = _t.feedUserSearchFailed; });
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SizedBox(height: MediaQuery.sizeOf(context).height * .72, child: Column(children: [
      Padding(padding: const EdgeInsets.all(18), child: Text(_t.feedSelectRecipients,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900))),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(
        controller: _controller, onChanged: _searchChanged,
        decoration: InputDecoration(hintText: _t.feedSearchUsersHint, prefixIcon: const Icon(Icons.search_rounded)),
      )),
      if (_selected.isNotEmpty) Padding(padding: const EdgeInsets.all(8),
        child: Text(_t.feedSelectedPeople(_selected.length))),
      Expanded(child: _loading ? const Center(child: CircularProgressIndicator())
        : _error != null ? Center(child: Text(_error!))
        : _users.isEmpty ? Center(child: Text(_t.feedSearchUsersPrompt))
        : ListView.builder(itemCount: _users.length, itemBuilder: (context, index) {
          final user = _users[index]; final id = user['id'] as String;
          final url = user['avatar_url'] as String?;
          final username = user['username'] as String? ?? '';
          final selected = _selected.containsKey(id);
          return ListTile(
            leading: CircleAvatar(backgroundImage: url == null ? null : NetworkImage(url),
              child: url == null ? Text(username.isEmpty ? '?' : username[0].toUpperCase()) : null),
            title: Text((user['display_name'] as String?)?.trim().isNotEmpty == true
              ? user['display_name'] as String : '@$username'),
            subtitle: Text('@$username', textDirection: TextDirection.ltr),
            trailing: Checkbox(value: selected, onChanged: (_) => setState(() {
              selected ? _selected.remove(id) : _selected[id] = user;
            })),
            onTap: () => setState(() { selected ? _selected.remove(id) : _selected[id] = user; }),
          );
        })),
      SafeArea(top: false, child: Padding(padding: const EdgeInsets.all(14), child: SizedBox(width: double.infinity,
        child: FilledButton.icon(
          onPressed: _selected.isEmpty ? null : () => Navigator.pop(context, _selected.values.toList()),
          icon: const Icon(Icons.send_rounded), label: Text(_t.feedSendToCount(_selected.length)),
        )))),
    ])),
  );
}
