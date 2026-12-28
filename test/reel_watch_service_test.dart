import 'package:flutter_test/flutter_test.dart';
import 'package:homagram/features/home/data/reel_watch_service.dart';

void main() {
  group('ReelWatchSession', () {
    test('parses authoritative playback snapshot', () {
      final session = ReelWatchSession.fromMap({
        'id': 'session-1',
        'conversation_id': 'conversation-1',
        'invited_by': 'user-a',
        'invited_user_id': 'user-b',
        'status': 'active',
        'event_sequence': 42,
        'playback_position_ms': 12500,
        'is_playing': true,
        'current_post_id': 'reel-1',
        'created_at': '2026-12-28T10:00:00Z',
        'started_at': '2026-12-28T10:00:03Z',
        'ended_at': null,
        'expires_at': '2026-12-28T12:00:03Z',
      });

      expect(session.id, 'session-1');
      expect(session.status, 'active');
      expect(session.eventSequence, 42);
      expect(session.playbackPositionMs, 12500);
      expect(session.isPlaying, isTrue);
      expect(session.currentPostId, 'reel-1');
      expect(session.endedAt, isNull);
    });

    test('uses safe defaults for nullable playback values', () {
      final session = ReelWatchSession.fromMap({
        'id': 'session-2',
        'conversation_id': 'conversation-2',
        'invited_by': 'user-a',
        'invited_user_id': 'user-b',
        'status': 'pending',
        'created_at': '2026-12-28T10:00:00Z',
      });

      expect(session.eventSequence, 0);
      expect(session.playbackPositionMs, 0);
      expect(session.isPlaying, isFalse);
      expect(session.currentPostId, isNull);
    });
  });
}
