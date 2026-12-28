import 'package:supabase_flutter/supabase_flutter.dart';

class OfficialAnnouncementService {
  OfficialAnnouncementService._();
  static SupabaseClient get _client => Supabase.instance.client;

  static Future<List<Map<String, dynamic>>> loadCampaigns() async {
    final rows = await _client.from('official_announcements')
      .select('id,title,body,priority,status,scheduled_at,published_at,created_at,recipient_count,action_url')
      .order('created_at', ascending: false).limit(100);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  static Future<void> saveDraft({
    required String title,
    required String body,
    required String priority,
    String? actionUrl,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Authentication required');
    await _client.from('official_announcements').insert({
      'title': title.trim(),
      'body': body.trim(),
      'priority': priority,
      'action_url': actionUrl?.trim().isEmpty == true ? null : actionUrl?.trim(),
      'created_by': userId,
    });
  }

  static Future<Map<String, dynamic>> publish(String id) async {
    final result = await _client.rpc('admin_publish_official_announcement',
      params: {'p_announcement_id': id});
    if (result is! Map) throw const FormatException('Invalid publish response');
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, int>> loadCampaignMetrics(String id) async {
    final rows = await _client.from('official_announcement_deliveries')
      .select('notification_id').eq('announcement_id', id);
    final notificationIds = rows.map((r) => r['notification_id'] as String?)
      .whereType<String>().toList();
    if (notificationIds.isEmpty) return {'queued': 0, 'read': 0, 'unread': 0};
    final notifications = await _client.from('notifications')
      .select('id,is_read').inFilter('id', notificationIds);
    final read = notifications.where((r) => r['is_read'] == true).length;
    return {'queued': notifications.length, 'read': read, 'unread': notifications.length - read};
  }
}
