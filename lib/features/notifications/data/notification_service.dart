import 'package:supabase_flutter/supabase_flutter.dart';

import '../../auth/data/auth_service.dart';

class NotificationService {
  NotificationService._();

  static SupabaseClient get _client => AuthService.client;

  static Future<List<Map<String, dynamic>>> load({int limit = 100}) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return [];
    final rows = await _client.from('notifications')
        .select('id,actor_id,type,entity_id,entity_type,message,priority,is_read,created_at')
        .eq('recipient_id', userId)
        .order('created_at', ascending: false)
        .limit(limit);
    final items = List<Map<String, dynamic>>.from(rows);
    final announcementIds = items.where((e) => e['type'] == 'official_announcement')
        .map((e) => e['entity_id'] as String?).whereType<String>().toSet().toList();
    if (announcementIds.isNotEmpty) {
      final announcements = await _client.from('official_announcements')
          .select('id,title,image_url,action_url,priority')
          .inFilter('id', announcementIds);
      final byAnnouncementId = {for (final row in announcements)
        row['id'] as String: Map<String, dynamic>.from(row)};
      for (final item in items) {
        final id = item['entity_id'] as String?;
        if (item['type'] == 'official_announcement' && id != null) {
          item['announcement'] = byAnnouncementId[id];
        }
      }
    }
    final channelConversationIds = items
        .where((item) => item['type'] == 'message_new')
        .map((item) => item['entity_id'] as String?)
        .whereType<String>()
        .toSet()
        .toList();
    final channelByConversation = <String, Map<String, dynamic>>{};
    if (channelConversationIds.isNotEmpty) {
      final conversationRows = await _client.from('conversations')
          .select('id,kind,title,photo_path')
          .eq('kind', 'channel')
          .inFilter('id', channelConversationIds);
      final channelRows = await _client.from('channels')
          .select('conversation_id,slug,is_public,is_verified')
          .inFilter('conversation_id', channelConversationIds);
      final channelIds = channelRows.map((row) => row['conversation_id'] as String).toSet();
      for (final row in conversationRows) {
        final id = row['id'] as String;
        if (!channelIds.contains(id)) continue;
        final channel = Map<String, dynamic>.from(row);
        final path = channel['photo_path'] as String?;
        if (path != null && path.isNotEmpty) {
          try {
            channel['photo_url'] = await _client.storage
                .from('conversation-photos').createSignedUrl(path, 1800);
          } catch (_) {
            channel['photo_url'] = null;
          }
        }
        channelByConversation[id] = channel;
      }
    }
    for (final item in items) {
      final id = item['entity_id'] as String?;
      if (item['type'] == 'message_new' && id != null &&
          channelByConversation.containsKey(id)) {
        item['channel'] = channelByConversation[id];
      }
    }
    final ids = items.where((e) => e['channel'] == null)
        .map((e) => e['actor_id'] as String?)
        .whereType<String>().toSet().toList();
    if (ids.isEmpty) return items;
    final profiles = await _client.from('profiles')
        .select('id,username,display_name,avatar_path').inFilter('id', ids);
    final byId = {for (final p in profiles) p['id'] as String: Map<String, dynamic>.from(p)};
    await Future.wait(byId.values.map((profile) async {
      final path = profile['avatar_path'] as String?;
      if (path == null || path.isEmpty) return;
      try {
        profile['avatar_url'] = await _client.storage.from('avatars').createSignedUrl(path, 1800);
      } catch (_) {
        profile['avatar_url'] = null;
      }
    }));
    for (final item in items) {
      final actorId = item['actor_id'] as String?;
      item['actor'] = actorId == null ? null : byId[actorId];
    }
    return items;
  }

  static Future<int> unreadCount() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return 0;
    final rows = await _client.from('notifications')
        .select('id').eq('recipient_id', userId).eq('is_read', false);
    return rows.length;
  }

  static Future<void> updatePreferences({
    required bool socialEnabled,
    required bool messagesEnabled,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;
    await _client.from('user_notification_preferences').upsert({
      'user_id': userId,
      'social_enabled': socialEnabled,
      'messages_enabled': messagesEnabled,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  static Future<Map<String, bool>> loadPreferences() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return {'social': true, 'messages': true};
    final row = await _client.from('user_notification_preferences')
        .select('social_enabled,messages_enabled')
        .eq('user_id', userId).maybeSingle();
    return {
      'social': row?['social_enabled'] as bool? ?? true,
      'messages': row?['messages_enabled'] as bool? ?? true,
    };
  }

  static Future<void> markRead(String id) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;
    await _client.from('notifications').update({'is_read': true})
        .eq('id', id).eq('recipient_id', userId);
  }

  static Future<void> markAllRead() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;
    await _client.from('notifications').update({'is_read': true})
        .eq('recipient_id', userId).eq('is_read', false);
  }
}