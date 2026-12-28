import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

class ReelWatchSession {
  const ReelWatchSession({
    required this.id,
    required this.conversationId,
    required this.invitedBy,
    required this.invitedUserId,
    required this.status,
    required this.eventSequence,
    required this.playbackPositionMs,
    required this.isPlaying,
    required this.createdAt,
    this.currentPostId,
    this.startedAt,
    this.endedAt,
    this.expiresAt,
  });

  final String id;
  final String conversationId;
  final String invitedBy;
  final String invitedUserId;
  final String status;
  final int eventSequence;
  final int playbackPositionMs;
  final bool isPlaying;
  final String? currentPostId;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final DateTime? expiresAt;

  factory ReelWatchSession.fromMap(Map<String, dynamic> row) {
    DateTime? date(String key) => row[key] == null
        ? null
        : DateTime.tryParse(row[key].toString())?.toLocal();

    return ReelWatchSession(
      id: row['id'] as String,
      conversationId: row['conversation_id'] as String,
      invitedBy: row['invited_by'] as String,
      invitedUserId: row['invited_user_id'] as String,
      status: row['status'] as String,
      eventSequence: (row['event_sequence'] as num?)?.toInt() ?? 0,
      playbackPositionMs: (row['playback_position_ms'] as num?)?.toInt() ?? 0,
      isPlaying: row['is_playing'] == true,
      currentPostId: row['current_post_id'] as String?,
      createdAt: date('created_at') ?? DateTime.fromMillisecondsSinceEpoch(0),
      startedAt: date('started_at'),
      endedAt: date('ended_at'),
      expiresAt: date('expires_at'),
    );
  }
}

class ReelWatchService {
  ReelWatchService._();

  static SupabaseClient get _client => Supabase.instance.client;

  static String _newUuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  static Future<String> createInvite(String conversationId) async {
    final result = await _client.rpc('create_reel_watch_invite', params: {
      'p_conversation_id': conversationId,
    });
    return result.toString();
  }

  static Future<void> respondToInvite({
    required String sessionId,
    required bool accept,
  }) async {
    await _client.rpc('respond_reel_watch_invite', params: {
      'p_session_id': sessionId,
      'p_accept': accept,
    });
  }

  static Future<ReelWatchSession?> loadSession(String sessionId) async {
    final row = await _client.from('reel_watch_sessions')
        .select()
        .eq('id', sessionId)
        .maybeSingle();
    return row == null
        ? null
        : ReelWatchSession.fromMap(Map<String, dynamic>.from(row));
  }

  static Future<ReelWatchSession?> loadActiveSession(String conversationId) async {
    final row = await _client.from('reel_watch_sessions')
        .select()
        .eq('conversation_id', conversationId)
        .eq('status', 'active')
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .order('created_at', ascending: false)
        .limit(1)
        .maybeSingle();
    return row == null
        ? null
        : ReelWatchSession.fromMap(Map<String, dynamic>.from(row));
  }

  static Future<List<ReelWatchSession>> loadPendingInvites() async {
    final rows = await _client.from('reel_watch_sessions')
        .select()
        .eq('status', 'pending')
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .order('created_at', ascending: false)
        .limit(30);
    return rows.map((row) =>
        ReelWatchSession.fromMap(Map<String, dynamic>.from(row))).toList();
  }

  static Future<int> setPlaybackState({
    required String sessionId,
    required String action,
    String? postId,
    int positionMs = 0,
  }) async {
    final result = await _client.rpc('set_reel_watch_state', params: {
      'p_session_id': sessionId,
      'p_client_event_id': _newUuid(),
      'p_event_type': action,
      'p_post_id': postId,
      'p_position_ms': positionMs,
    });
    return (result as num).toInt();
  }

  static Future<bool> createSharedLike({
    required String sessionId,
    required String postId,
  }) async {
    final result = await _client.rpc('create_reel_watch_shared_like', params: {
      'p_session_id': sessionId,
      'p_post_id': postId,
    });
    return result == true;
  }

  static Future<int> sendReaction({
    required String sessionId,
    required String emoji,
  }) async {
    final result = await _client.rpc('send_reel_watch_reaction', params: {
      'p_session_id': sessionId,
      'p_emoji': emoji,
    });
    return (result as num).toInt();
  }

  static Future<String> createComment({
    required String sessionId,
    required String postId,
    required String body,
  }) async {
    final result = await _client.rpc('create_reel_watch_comment', params: {
      'p_session_id': sessionId,
      'p_post_id': postId,
      'p_body': body,
    });
    return result.toString();
  }

  static Future<void> leaveSession(String sessionId) async {
    await _client.rpc('end_reel_watch_session', params: {
      'p_session_id': sessionId,
      'p_reason': 'left',
    });
  }

  static Future<List<Map<String, dynamic>>> loadHistory(String sessionId) async {
    final rows = await _client.from('reel_watch_session_reels')
        .select('post_id,first_seen_at,last_seen_at,max_position_ms')
        .eq('session_id', sessionId)
        .order('first_seen_at');
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  static Future<List<Map<String, dynamic>>> loadEvents({
    required String sessionId,
    int afterSequence = 0,
    int limit = 100,
  }) async {
    final rows = await _client.from('reel_watch_session_events')
        .select('event_sequence,actor_id,event_type,post_id,payload,created_at')
        .eq('session_id', sessionId)
        .gt('event_sequence', afterSequence)
        .order('event_sequence')
        .limit(limit.clamp(1, 200).toInt());
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  static RealtimeChannel watchSession({
    required String sessionId,
    required void Function(Map<String, dynamic>) onSnapshot,
    required void Function(Map<String, dynamic>) onEvent,
  }) {
    return _client.channel('reel-watch-$sessionId')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'reel_watch_sessions',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'id',
          value: sessionId,
        ),
        callback: (payload) {
          final record = payload.newRecord;
          if (record.isNotEmpty) onSnapshot(Map<String, dynamic>.from(record));
        },
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'reel_watch_session_events',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'session_id',
          value: sessionId,
        ),
        callback: (payload) {
          final record = payload.newRecord;
          if (record.isNotEmpty) onEvent(Map<String, dynamic>.from(record));
        },
      )
      .subscribe();
  }

  static Future<void> removeChannel(RealtimeChannel channel) async {
    await _client.removeChannel(channel);
  }
}
