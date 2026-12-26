import 'package:flutter/material.dart';

import '../../../app/presentation/homagram_branding.dart';
import '../../../app/theme/app_theme.dart';
import '../../auth/data/auth_service.dart';
import 'feed_screen.dart' show PostCard;

/// Private collection of posts and Reels saved by the signed-in user.
class SavedPostsScreen extends StatefulWidget {
  const SavedPostsScreen({super.key});

  @override
  State<SavedPostsScreen> createState() => _SavedPostsScreenState();
}

class _SavedPostsScreenState extends State<SavedPostsScreen> {
  late Future<List<Map<String, dynamic>>> _savedPosts;

  @override
  void initState() {
    super.initState();
    _savedPosts = _loadSavedPosts();
  }

  Future<List<Map<String, dynamic>>> _loadSavedPosts() async {
    final client = AuthService.client;
    final userId = client.auth.currentUser!.id;
    final savedRows = await client
        .from('saved_posts')
        .select('post_id,created_at')
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(200);

    if (savedRows.isEmpty) return [];
    final ids = savedRows.map((row) => row['post_id'] as String).toList();
    final rows = await client
        .from('posts')
        .select('id,author_id,author_username,author_display_name,caption,media_path,media_type,cover_path,created_at,is_public,is_reel')
        .inFilter('id', ids);

    final byId = <String, Map<String, dynamic>>{
      for (final row in rows)
        row['id'] as String: Map<String, dynamic>.from(row),
    };
    final authorIds = rows
        .map((row) => row['author_id'] as String)
        .toSet()
        .toList();
    final profiles = authorIds.isEmpty
        ? <dynamic>[]
        : await client
            .from('profiles')
            .select('id,avatar_path')
            .inFilter('id', authorIds);
    final avatarPaths = <String, String>{
      for (final profile in profiles)
        if (profile['avatar_path'] is String &&
            (profile['avatar_path'] as String).isNotEmpty)
          profile['id'] as String: profile['avatar_path'] as String,
    };

    final result = <Map<String, dynamic>>[];
    // Keep the user's save order, newest first, rather than database IN order.
    for (final saved in savedRows) {
      final post = byId[saved['post_id'] as String];
      if (post == null) continue;
      final authorId = post['author_id'] as String;
      final avatarPath = avatarPaths[authorId];
      if (avatarPath != null) {
        try {
          post['author_avatar_url'] = await client.storage
              .from('avatars')
              .createSignedUrl(avatarPath, 3600);
        } catch (_) {}
      }
      final mediaPath = post['media_path'] as String?;
      if (mediaPath != null && mediaPath.isNotEmpty) {
        try {
          post['media_url'] = await client.storage
              .from('post-media')
              .createSignedUrl(mediaPath, 3600);
        } catch (_) {
          post['media_unavailable'] = true;
        }
      }
      final coverPath = post['cover_path'] as String?;
      if (coverPath != null && coverPath.isNotEmpty) {
        try {
          post['cover_url'] = await client.storage
              .from('post-media')
              .createSignedUrl(coverPath, 3600);
        } catch (_) {}
      }
      result.add(post);
    }
    return result;
  }

  Future<void> _refresh() async {
    final next = _loadSavedPosts();
    setState(() => _savedPosts = next);
    await next;
  }

  void _removeFromCollection(String postId) {
    final current = _savedPosts;
    setState(() {
      _savedPosts = current.then(
        (items) => items.where((post) => post['id'] != postId).toList(),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ذخیره‌شده‌ها'),
        centerTitle: false,
        actions: [
          IconButton(
            tooltip: 'بروزرسانی',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: HomaGramEntrance(
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _savedPosts,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return _message(
                icon: Icons.cloud_off_rounded,
                title: 'بارگذاری ذخیره‌شده‌ها انجام نشد',
                subtitle: 'اتصال را بررسی کنید و دوباره تلاش کنید.',
                action: TextButton.icon(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('تلاش مجدد'),
                ),
              );
            }
            final posts = snapshot.data ?? [];
            if (posts.isEmpty) {
              return _message(
                icon: Icons.bookmark_border_rounded,
                title: 'هنوز چیزی ذخیره نکرده‌اید',
                subtitle: 'پست‌ها و ریلزهایی که ذخیره می‌کنید، اینجا در دسترس خواهند بود.',
              );
            }
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 120),
                itemCount: posts.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (context, index) {
                  final post = posts[index];
                  final id = post['id'] as String;
                  return PostCard(
                    key: ValueKey('saved-$id'),
                    post: post,
                    onSavedChanged: () => _removeFromCollection(id),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _message({
    required IconData icon,
    required String title,
    required String subtitle,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: HomaGramTheme.turquoise.withValues(alpha: .12),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 34, color: HomaGramTheme.turquoise),
              ),
              const SizedBox(height: 20),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 9),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      height: 1.8,
                    ),
              ),
              if (action != null) ...[
                const SizedBox(height: 16),
                action,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
