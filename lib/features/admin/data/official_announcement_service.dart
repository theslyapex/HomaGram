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
    String? imageUrl,
    DateTime? scheduledAt,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Authentication required');
    if (scheduledAt != null && !scheduledAt.isAfter(DateTime.now())) {
      throw ArgumentError('Scheduled publication must be in the future');
    }
    await _client.from('official_announcements').insert({
      'title': title.trim(),
      'body': body.trim(),
      'priority': priority,
      'action_url': actionUrl?.trim().isEmpty == true ? null : actionUrl?.trim(),
      'image_url': imageUrl?.trim().isEmpty == true ? null : imageUrl?.trim(),
      'created_by': userId,
      'status': scheduledAt == null ? 'draft' : 'scheduled',
      'scheduled_at': scheduledAt?.toUtc().toIso8601String(),
    });
  }

  static Future<void> cancelScheduled(String id) async {
    final updated = await _client.from('official_announcements').update({
      'status': 'cancelled',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', id).eq('status', 'scheduled').select('id').maybeSingle();
    if (updated == null) {
      throw StateError('This announcement is no longer scheduled');
    }
  }

  static Future<Map<String, dynamic>> publish(String id) async {
    final result = await _client.rpc('admin_publish_official_announcement',
      params: {'p_announcement_id': id});
    if (result is! Map) throw const FormatException('Invalid publish response');
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, int>> loadCampaignMetrics(String id) async {
    final result = await _client.rpc('admin_official_announcement_metrics',
      params: {'p_announcement_id': id});
    if (result is! Map) throw const FormatException('Invalid announcement metrics');
    int value(String key) => (result[key] as num?)?.toInt() ?? 0;
    return {
      'queued': value('queued'), 'read': value('read'),
      'unread': value('unread'), 'recipients': value('recipients'),
    };
  }
}
