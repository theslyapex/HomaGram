import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ConversationPreview {
  const ConversationPreview({
    required this.id,
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.updatedAt,
    this.peerUserId,
    this.photoUrl,
    this.isVerifiedChannel = false,
    this.unreadCount = 0,
  });

  final String id;
  final String kind;
  final String title;
  final String subtitle;
  final DateTime updatedAt;
  final String? peerUserId;
  final String? photoUrl;
  final bool isVerifiedChannel;
  final int unreadCount;
}

class MessagingService {
  MessagingService._();

  static SupabaseClient get _client => Supabase.instance.client;
  static String get _userId => _client.auth.currentUser!.id;

  static const int _regularMaxMediaBytes = 100 * 1024 * 1024;
  static const int _adminMaxMediaBytes = 200 * 1024 * 1024;

  static bool get _isLargeUploadAdmin =>
      (_client.auth.currentUser?.email ?? '').trim().toLowerCase() ==
      'theslyapex@gmail.com';

  static int get maxMediaBytesForCurrentUser =>
      _isLargeUploadAdmin ? _adminMaxMediaBytes : _regularMaxMediaBytes;

  static int get maxMediaMegabytesForCurrentUser =>
      maxMediaBytesForCurrentUser ~/ (1024 * 1024);

  static Future<List<ConversationPreview>> loadInbox({bool archived = false}) async {
    final memberships = archived
        ? await _client.from('conversation_members')
            .select('conversation_id')
            .eq('user_id', _userId)
            .isFilter('left_at', null)
            .not('archived_at', 'is', null)
        : await _client.from('conversation_members')
            .select('conversation_id')
            .eq('user_id', _userId)
            .isFilter('left_at', null)
            .isFilter('archived_at', null);

    if (memberships.isEmpty) return [];

    final ids = memberships
        .map((row) => row['conversation_id'] as String)
        .toSet()
        .toList(growable: false);

    // Fetch inbox data in batches rather than issuing two or three requests
    // for every conversation. This keeps inbox latency predictable as it grows.
    final results = await Future.wait([
      _client
          .from('conversations')
          .select('id,kind,title,photo_path,updated_at')
          .inFilter('id', ids)
          .order('updated_at', ascending: false),
      _client
          .from('conversation_members')
          .select('conversation_id,user_id')
          .inFilter('conversation_id', ids)
          .isFilter('left_at', null),
      _client
          .from('messages')
          .select('id,conversation_id,sender_id,body,message_type,deleted_at,created_at')
          .inFilter('conversation_id', ids)
          .order('created_at', ascending: false)
          .limit(1000),
    ]);

    final conversations = results[0] as List;
    final allMembers = results[1] as List;
    final channelIds = conversations.where((row) => row['kind'] == 'channel').map((row) => row['id'] as String).toList();
    final channelRows = channelIds.isEmpty ? <dynamic>[] : await _client.from('channels').select('conversation_id,is_verified').inFilter('conversation_id', channelIds);
    final recentMessages = results[2] as List;
    final messageIds = recentMessages
        .where((row) => row['sender_id'] != _userId && row['deleted_at'] == null)
        .map((row) => row['id'] as String)
        .toList(growable: false);
    final readRows = messageIds.isEmpty
        ? <dynamic>[]
        : await _client.from('message_receipts')
            .select('message_id')
            .eq('user_id', _userId)
            .not('read_at', 'is', null)
            .inFilter('message_id', messageIds);
    final readMessageIds = readRows
        .map((row) => row['message_id'] as String)
        .toSet();
    final unreadByConversation = <String, int>{};
    for (final message in recentMessages) {
      final messageId = message['id'] as String;
      if (message['sender_id'] == _userId ||
          message['deleted_at'] != null ||
          readMessageIds.contains(messageId)) continue;
      final conversationId = message['conversation_id'] as String;
      unreadByConversation.update(conversationId, (count) => count + 1,
          ifAbsent: () => 1);
    }

    final otherUserIds = allMembers
        .where((row) => row['user_id'] != _userId)
        .map((row) => row['user_id'] as String)
        .toSet()
        .toList(growable: false);

    final profiles = otherUserIds.isEmpty
        ? <dynamic>[]
        : await _client
            .from('profiles')
            .select('id,display_name,username,avatar_path')
            .inFilter('id', otherUserIds);

    final profileById = {
      for (final profile in profiles)
        profile['id'] as String: Map<String, dynamic>.from(profile),
    };
    // Avatar objects live in a private bucket. Resolve short-lived URLs for
    // inbox rows rather than passing storage paths directly to NetworkImage.
    await Future.wait(profileById.values.map((profile) async {
      final path = profile['avatar_path'] as String?;
      if (path == null || path.isEmpty) return;
      try {
        profile['avatar_url'] = await _client.storage
            .from('avatars').createSignedUrl(path, 3600);
      } catch (error) {
        debugPrint('Inbox avatar signing failed: $error');
        profile['avatar_url'] = null;
      }
    }));

    final otherMemberByConversation = <String, String>{};
    for (final member in allMembers) {
      final userId = member['user_id'] as String;
      if (userId != _userId) {
        otherMemberByConversation.putIfAbsent(
          member['conversation_id'] as String,
          () => userId,
        );
      }
    }

    final latestByConversation = <String, Map<String, dynamic>>{};
    for (final row in recentMessages) {
      latestByConversation.putIfAbsent(
        row['conversation_id'] as String,
        () => Map<String, dynamic>.from(row),
      );
    }

    final photoEntries = await Future.wait(conversations.map((conversation) async {
      if (conversation['kind'] == 'direct') {
        return MapEntry<String, String?>(
          conversation['id'] as String,
          otherMemberByConversation[conversation['id']] == null
              ? null
              : profileById[otherMemberByConversation[conversation['id']]]?['avatar_url'] as String?,
        );
      }
      final path = conversation['photo_path'] as String?;
      if (path == null || path.isEmpty) {
        return MapEntry<String, String?>(conversation['id'] as String, null);
      }
      try {
        final url = await _client.storage.from('conversation-photos')
            .createSignedUrl(path, 3600);
        return MapEntry<String, String?>(conversation['id'] as String, url);
      } catch (_) {
        return MapEntry<String, String?>(conversation['id'] as String, null);
      }
    }));
    final photoUrlByConversation = Map<String, String?>.fromEntries(photoEntries);

    final previews = <ConversationPreview>[];
    for (final conversation in conversations) {
      final id = conversation['id'] as String;
      final kind = conversation['kind'] as String;
      var title = (conversation['title'] as String?)?.trim();
      if (title == null || title.isEmpty) title = 'گفت‌وگوی خصوصی';

      if (kind == 'direct') {
        final otherUserId = otherMemberByConversation[id];
        final profile = otherUserId == null ? null : profileById[otherUserId];
        if (profile != null) {
          final displayName = (profile['display_name'] as String?)?.trim();
          final username = (profile['username'] as String?)?.trim();
          title = displayName != null && displayName.isNotEmpty
              ? displayName
              : username != null && username.isNotEmpty
                  ? '@$username'
                  : title;
        }
      }

      final latest = latestByConversation[id];
      var subtitle = 'هنوز پیامی ارسال نشده';
      if (latest != null) {
        if (latest['deleted_at'] != null) {
          subtitle = 'پیام حذف شده است';
        } else if (latest['message_type'] == 'image') {
          subtitle = 'تصویر';
        } else if (latest['message_type'] == 'video') {
          subtitle = 'ویدئو';
        } else if (latest['message_type'] == 'audio') {
          subtitle = 'فایل صوتی';
        } else if (latest['message_type'] == 'file') {
          subtitle = 'فایل';
        } else {
          subtitle = (latest['body'] as String?) ?? '';
        }
      }

      final photoUrl = photoUrlByConversation[id];

      previews.add(ConversationPreview(
        id: id,
        kind: kind,
        title: title,
        subtitle: subtitle,
        updatedAt: DateTime.tryParse(
              conversation['updated_at'] as String? ?? '',
            ) ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        peerUserId: kind == 'direct' ? otherMemberByConversation[id] : null,
        photoUrl: photoUrl,
        isVerifiedChannel: kind == 'channel' && channelRows.any((row) => row['conversation_id'] == id && row['is_verified'] == true),
        unreadCount: unreadByConversation[id] ?? 0,
      ));
    }

    previews.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return previews;
  }

  static Future<String?> loadDirectPeerUserId(String conversationId) async {
    final rows = await _client.from('conversation_members')
        .select('user_id')
        .eq('conversation_id', conversationId)
        .isFilter('left_at', null);
    for (final row in rows) {
      final id = row['user_id'] as String?;
      if (id != null && id != _userId) return id;
    }
    return null;
  }

  static Future<Map<String, dynamic>?> loadDirectPeerProfile(
    String conversationId,
  ) async {
    final peerId = await loadDirectPeerUserId(conversationId);
    if (peerId == null) return null;
    final profile = await _client.from('profiles')
        .select('id,username,display_name,avatar_path')
        .eq('id', peerId)
        .maybeSingle();
    if (profile == null) return null;
    final result = Map<String, dynamic>.from(profile);
    final avatarPath = result['avatar_path'] as String?;
    if (avatarPath != null && avatarPath.isNotEmpty) {
      try {
        result['avatar_url'] = await _client.storage
            .from('avatars').createSignedUrl(avatarPath, 3600);
      } catch (_) {
        result['avatar_url'] = null;
      }
    }
    return result;
  }

  static Future<List<Map<String, dynamic>>> searchUsers(String query) async {
    final term = query.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '');
    if (term.length < 2) return [];
    final rows = await _client
        .from('profiles')
        .select('id,username,display_name,avatar_path')
        .neq('id', _userId)
        .ilike('username', '%$term%')
        .limit(20);
    final users = rows.map((row) => Map<String, dynamic>.from(row)).toList();
    await Future.wait(users.map((user) async {
      final path = user['avatar_path'] as String?;
      if (path == null || path.isEmpty) return;
      try {
        user['avatar_url'] = await _client.storage
            .from('avatars').createSignedUrl(path, 3600);
      } catch (_) {
        user['avatar_url'] = null;
      }
    }));
    return users;
  }

  static Future<String> createDirectConversation(String targetUserId) async {
    final result = await _client.rpc(
      'create_direct_conversation',
      params: {'p_target_user': targetUserId},
    );
    return result as String;
  }

  static Future<void> setConversationArchived(
    String conversationId, {
    required bool archived,
  }) async {
    final updated = await _client.from('conversation_members').update({
      'archived_at': archived ? DateTime.now().toUtc().toIso8601String() : null,
    }).eq('conversation_id', conversationId).eq('user_id', _userId)
      .isFilter('left_at', null)
      .select('conversation_id');
    if (updated.isEmpty) {
      throw StateError('Conversation archive state was not updated for the active member.');
    }
  }

  static Future<void> leaveConversation(String conversationId) async {
    await _client.rpc(
      'leave_conversation',
      params: {'p_conversation_id': conversationId},
    );
  }

  static Future<void> deleteOwnedCommunity(String conversationId) async {
    await _client.rpc('delete_owned_community', params: {
      'p_conversation_id': conversationId,
    });
  }

  static Future<List<dynamic>> _loadChannelMessageViewCounts(
    List<String> messageIds,
  ) async {
    try {
      final result = await _client.rpc('get_channel_message_view_counts', params: {
        'p_message_ids': messageIds,
      });
      return result is List ? result : <dynamic>[];
    } catch (error) {
      // Keep chat loading available while an older backend is awaiting migration.
      debugPrint('Channel message view counts unavailable: $error');
      return <dynamic>[];
    }
  }

  static Future<List<Map<String, dynamic>>> loadMessages(
    String conversationId,
  ) async {
    final rows = await _client
        .from('messages')
        .select('id,sender_id,body,message_type,reply_to_id,deleted_at,deleted_by,forwarded_from_sender_id,forwarded_from_display_name,created_at,edited_at')
        .eq('conversation_id', conversationId)
        .order('created_at', ascending: true)
        .limit(200);
    final messages = rows.map((row) => Map<String, dynamic>.from(row)).toList();
    if (messages.isEmpty) return messages;

    final ids = messages.map((m) => m['id'] as String).toList();
    final replyIds = messages
        .map((m) => m['reply_to_id'] as String?)
        .whereType<String>()
        .toSet()
        .toList();
    final deletedByIds = messages
        .map((m) => m['deleted_by'] as String?)
        .whereType<String>()
        .toSet()
        .toList();

    // Independent metadata queries run together to reduce round trips.
    final metadata = await Future.wait<dynamic>([
      replyIds.isEmpty
          ? Future<List<dynamic>>.value(<dynamic>[])
          : _client.from('messages')
              .select('id,body,deleted_at')
              .eq('conversation_id', conversationId)
              .inFilter('id', replyIds),
      _client.from('message_attachments')
          .select('id,message_id,storage_path,uploader_id,mime_type,file_name,size_bytes,is_view_once,duration_ms')
          .inFilter('message_id', ids),
      _client.from('message_reactions')
          .select('message_id,user_id,emoji').inFilter('message_id', ids),
      _client.from('message_receipts')
          .select('message_id,user_id,read_at').inFilter('message_id', ids),
      _client.from('message_stars')
          .select('message_id,user_id').eq('user_id', _userId).inFilter('message_id', ids),
      _client.from('conversation_pins')
          .select('message_id').eq('conversation_id', conversationId).inFilter('message_id', ids),
      deletedByIds.isEmpty
          ? Future<List<dynamic>>.value(<dynamic>[])
          : _client.from('profiles')
              .select('id,display_name,username').inFilter('id', deletedByIds),
      _loadChannelMessageViewCounts(ids),
    ]);

    final replyRows = metadata[0] as List;
    final attachments = metadata[1] as List;
    final reactions = metadata[2] as List;
    final receipts = metadata[3] as List;
    final stars = metadata[4] as List;
    final pins = metadata[5] as List;
    final deletedProfiles = metadata[6] as List;
    final viewCountRows = metadata[7] as List;
    final viewCountsById = {
      for (final row in viewCountRows)
        row['message_id'] as String: (row['view_count'] as num).toInt(),
    };

    final replyById = {
      for (final row in replyRows)
        row['id'] as String: row['deleted_at'] == null
            ? (row['body'] as String? ?? '')
            : 'پیام حذف شده است',
    };
    final deletedNames = {
      for (final profile in deletedProfiles)
        profile['id'] as String:
            (profile['display_name'] as String?)?.trim().isNotEmpty == true
                ? profile['display_name'] as String
                : '@${profile['username'] ?? ''}',
    };

    final timedAttachmentIds = attachments
        .where((item) => item['is_view_once'] == true)
        .map((item) => item['id'] as String)
        .toList();
    final viewedTimedIdsFuture = timedAttachmentIds.isEmpty
        ? Future<Set<String>>.value(<String>{})
        : _client.from('message_attachment_views')
            .select('attachment_id')
            .eq('viewer_id', _userId)
            .inFilter('attachment_id', timedAttachmentIds)
            .then((viewRows) => viewRows
                .map((row) => row['attachment_id'] as String)
                .toSet());

    final signingTasks = attachments
        .where((item) => item['is_view_once'] != true)
        .map((item) async {
          try {
            item['signed_url'] = await _client.storage.from('chat-media')
                .createSignedUrl(item['storage_path'] as String, 3600);
          } catch (_) {
            item['signed_url'] = null;
          }
        });
    await Future.wait<void>([
      ...signingTasks,
      viewedTimedIdsFuture.then<void>((_) {}),
    ]);
    final viewedTimedIds = await viewedTimedIdsFuture;
    for (final item in attachments) {
      if (item['is_view_once'] == true) {
        item['signed_url'] = null;
        item['viewed_by_me'] = viewedTimedIds.contains(item['id']);
      }
    }

    for (final message in messages) {
      final id = message['id'];
      final ownReceipts = receipts
          .where((receipt) => receipt['message_id'] == id)
          .toList();
      message['reply_to_body'] = replyById[message['reply_to_id']];
      message['attachments'] = attachments
          .where((attachment) => attachment['message_id'] == id)
          .toList();
      message['is_starred'] = stars.any((star) => star['message_id'] == id);
      message['is_pinned'] = pins.any((pin) => pin['message_id'] == id);
      message['deleted_by_name'] = deletedNames[message['deleted_by']];
      message['reactions'] = reactions
          .where((reaction) => reaction['message_id'] == id)
          .toList();
      message['read_count'] = ownReceipts.where((receipt) =>
          receipt['user_id'] != message['sender_id'] &&
          receipt['read_at'] != null).length;
      message['recipient_count'] = ownReceipts
          .where((receipt) => receipt['user_id'] != message['sender_id'])
          .length;
      message['view_count'] = viewCountsById[id] ?? 0;
    }
    return messages;
  }

  static Future<void> sendTextMessage(
    String conversationId,
    String body, {
    String? replyToId,
  }) async {
    final text = body.trim();
    if (text.isEmpty) return;
    await _client.from('messages').insert({
      'conversation_id': conversationId,
      'sender_id': _userId,
      'message_type': 'text',
      'body': text,
      if (replyToId != null) 'reply_to_id': replyToId,
    });
  }


  static Future<String> createGroupConversation({
    required String title,
    required List<String> memberIds,
  }) async {
    final result = await _client.rpc(
      'create_group_conversation',
      params: {'p_title': title.trim(), 'p_member_ids': memberIds},
    );
    return result as String;
  }


  static Future<void> sendMediaMessage({
    required String conversationId,
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    String? caption,
    bool viewOnce = false,
    int? durationMs,
    String? replyToId,
  }) async {
    if (viewOnce && !mimeType.startsWith('image/')) {
      throw ArgumentError('تصویر زمان‌دار فقط برای تصویر پشتیبانی می‌شود.');
    }
    final maxBytes = maxMediaBytesForCurrentUser;
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw ArgumentError(
        'حداکثر حجم مجاز ارسال فایل برای این حساب $maxMediaMegabytesForCurrentUser مگابایت است.',
      );
    }
    final kind = mimeType.startsWith('image/') ? 'image'
        : mimeType.startsWith('video/') ? 'video'
        : mimeType.startsWith('audio/') ? 'audio' : 'file';
    final label = kind == 'image' ? 'تصویر' : kind == 'video' ? 'ویدئو'
        : kind == 'audio' ? 'فایل صوتی' : 'فایل';
    final safeName = fileName
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final normalizedName = safeName.isEmpty || safeName == '.'
        ? 'attachment'
        : safeName.length > 255 ? safeName.substring(safeName.length - 255) : safeName;
    String? messageId;
    String? path;
    var stage = 'message row';
    try {
      final inserted = await _client.from('messages').insert({
        'conversation_id': conversationId, 'sender_id': _userId,
        'message_type': kind,
        'body': caption?.trim().isNotEmpty == true ? caption!.trim() : label,
        if (replyToId != null) 'reply_to_id': replyToId,
      }).select('id').single();
      messageId = inserted['id'] as String;
      path = '$conversationId/$_userId/$messageId/$normalizedName';

      stage = 'storage upload';
      await _client.storage.from('chat-media').uploadBinary(
        path, bytes, fileOptions: FileOptions(
          contentType: mimeType,
          cacheControl: '3600',
          upsert: false,
        ),
      );

      stage = 'attachment metadata';
      await _client.from('message_attachments').insert({
        'message_id': messageId, 'conversation_id': conversationId,
        'uploader_id': _userId, 'storage_path': path,
        'mime_type': mimeType, 'size_bytes': bytes.length,
        'file_name': normalizedName, 'is_view_once': viewOnce,
        if (durationMs != null) 'duration_ms': durationMs,
      });
    } catch (error, stackTrace) {
      // Keep the precise failing stage in device logs; don't silently mask the
      // Storage/PostgREST error behind the generic "media send failed" message.
      debugPrint('HomaGram media send failed at $stage: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (path != null) {
        try { await _client.storage.from('chat-media').remove([path]); } catch (_) {}
      }
      if (messageId != null) {
        try {
          await _client.from('messages').update({
            'deleted_at': DateTime.now().toUtc().toIso8601String(),
          }).eq('id', messageId);
        } catch (_) {}
      }
      rethrow;
    }
  }

  static Future<void> manageGroupMember(
    String conversationId, String targetUserId, String action,
  ) async {
    await _client.rpc('manage_group_member', params: {
      'p_conversation_id': conversationId,
      'p_target_user': targetUserId,
      'p_action': action,
    });
  }

  static Future<void> manageChannelMember(
    String conversationId, String targetUserId, String action,
  ) async {
    await _client.rpc('manage_channel_member', params: {
      'p_conversation_id': conversationId,
      'p_target_user': targetUserId,
      'p_action': action,
    });
  }

  static Future<void> updateChannelDetails({
    required String conversationId,
    required String title,
    required String slug,
    required String description,
  }) async {
    await _client.rpc('update_channel_details', params: {
      'p_conversation_id': conversationId,
      'p_title': title.trim(),
      'p_slug': slug.trim().toLowerCase(),
      'p_description': description.trim(),
    });
  }

  static Future<void> updateGroupTitle(String conversationId, String title) async {
    await _client.rpc('update_group_title', params: {
      'p_conversation_id': conversationId, 'p_title': title.trim(),
    });
  }

  static Future<String> createGroupInvite(
    String conversationId, {
    int expiresInHours = 168,
    int maxUses = 100,
  }) async {
    final result = await _client.rpc('create_group_invite', params: {
      'p_conversation_id': conversationId,
      'p_expires_in_hours': expiresInHours,
      'p_max_uses': maxUses,
    });
    return result as String;
  }

  static Future<List<Map<String, dynamic>>> loadGroupInvites(
    String conversationId,
  ) async {
    final rows = await _client.rpc('list_group_invites', params: {
      'p_conversation_id': conversationId,
    });
    return (rows as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<void> revokeGroupInvite(String inviteId) async {
    await _client.rpc('revoke_group_invite', params: {'p_invite_id': inviteId});
  }

  static Future<String> joinGroupByInvite(String token) async {
    final result = await _client.rpc('join_group_by_invite', params: {
      'p_token': token.trim().toLowerCase(),
    });
    return result as String;
  }

  static Future<void> updateGroupPermissions({
    required String conversationId,
    required bool membersCanSendMessages,
    required bool membersCanSendMedia,
    required bool membersCanAddMembers,
    required bool adminsCanChangeInfo,
    required bool adminsCanManageMembers,
  }) async {
    await _client.rpc('update_group_permissions', params: {
      'p_conversation_id': conversationId,
      'p_members_can_send_messages': membersCanSendMessages,
      'p_members_can_send_media': membersCanSendMedia,
      'p_members_can_add_members': membersCanAddMembers,
      'p_admins_can_change_info': adminsCanChangeInfo,
      'p_admins_can_manage_members': adminsCanManageMembers,
    });
  }

  static Future<void> updateGroupSlowMode({
    required String conversationId,
    required int seconds,
  }) async {
    await _client.rpc('update_group_slow_mode', params: {
      'p_conversation_id': conversationId,
      'p_seconds': seconds,
    });
  }

  static Future<void> updateGroupDetails({
    required String conversationId,
    required String title,
    required String description,
  }) async {
    await _client.rpc('update_group_details', params: {
      'p_conversation_id': conversationId,
      'p_title': title.trim(),
      'p_description': description.trim(),
    });
  }

  static Future<String> uploadConversationPhoto({
    required String conversationId,
    required Uint8List bytes,
    required String extension,
    required String mimeType,
  }) async {
    if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
      throw ArgumentError('حجم تصویر باید حداکثر ۵ مگابایت باشد.');
    }
    if (!const ['jpg', 'jpeg', 'png', 'webp'].contains(extension.toLowerCase()) ||
        !const ['image/jpeg', 'image/png', 'image/webp'].contains(mimeType)) {
      throw ArgumentError('فرمت تصویر پشتیبانی نمی‌شود.');
    }
    final path = '$conversationId/$_userId/cover-${DateTime.now().microsecondsSinceEpoch}.$extension';
    await _client.storage.from('conversation-photos').uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: mimeType, upsert: true),
    );
    try {
      await _client.rpc('update_conversation_photo', params: {
        'p_conversation_id': conversationId,
        'p_photo_path': path,
      });
    } catch (_) {
      // Delete the upload only when the database rejected the new path.
      try { await _client.storage.from('conversation-photos').remove([path]); } catch (_) {}
      rethrow;
    }
    // Signing is a separate display concern. If signing fails, keep the object:
    // the conversation already points to this durable storage path and a later
    // screen load can issue a fresh signed URL.
    return await _client.storage.from('conversation-photos').createSignedUrl(path, 3600);
  }

  static Future<List<Map<String, dynamic>>> loadConversationMembers(
    String conversationId,
  ) async {
    final rows = await _client.from('conversation_members')
        .select('user_id,role,joined_at')
        .eq('conversation_id', conversationId).isFilter('left_at', null)
        .order('joined_at');
    if (rows.isEmpty) return [];
    final ids = rows.map((row) => row['user_id'] as String).toList();
    final profiles = await _client.from('profiles')
        .select('id,username,display_name,avatar_path').inFilter('id', ids);
    final byId = {for (final profile in profiles) profile['id'] as String: profile};
    final result = rows.map((row) {
      final profile = byId[row['user_id']] ?? <String, dynamic>{};
      return <String, dynamic>{
        ...Map<String, dynamic>.from(row),
        'username': profile['username'] ?? '',
        'display_name': profile['display_name'] ?? '',
        'avatar_path': profile['avatar_path'],
      };
    }).toList();
    await Future.wait(result.map((member) async {
      final path = member['avatar_path'] as String?;
      if (path == null || path.isEmpty) return;
      try { member['avatar_url'] = await _client.storage.from('avatars').createSignedUrl(path, 1800); } catch (_) {}
    }));
    return result;
  }

  static Future<List<Map<String, dynamic>>> searchMessages(
    String conversationId, String query,
  ) async {
    final term = query.trim();
    if (term.length < 2) return [];
    final rows = await _client.from('messages')
        .select('id,sender_id,body,message_type,created_at,deleted_at')
        .eq('conversation_id', conversationId).isFilter('deleted_at', null)
        .ilike('body', '%$term%')
        .order('created_at', ascending: false).limit(50);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  static Future<void> editMessage(String messageId, String body) async {
    final text = body.trim();
    if (text.isEmpty || text.length > 10000) {
      throw ArgumentError('متن پیام باید بین ۱ تا ۱۰۰۰۰ نویسه باشد.');
    }
    await _client.from('messages').update({'body': text}).eq('id', messageId);
  }

  static Future<void> deleteMessage(String messageId) async {
    final message = await _client.from('messages')
        .select('conversation_id')
        .eq('id', messageId)
        .maybeSingle();
    if (message == null) return;
    final conversation = await _client.from('conversations')
        .select('kind')
        .eq('id', message['conversation_id'] as String)
        .maybeSingle();
    final isChannel = conversation?['kind'] == 'channel';
    final attachments = await _client.from('message_attachments')
        .select('id,storage_path,uploader_id')
        .eq('message_id', messageId);

    if (isChannel) {
      // The server verifies channel owner/admin privileges and physically
      // deletes the message row, so no "message deleted" tombstone remains.
      await _client.rpc('permanently_delete_channel_message',
          params: {'p_message_id': messageId});
      final paths = attachments
          .map((row) => row['storage_path'] as String?)
          .whereType<String>()
          .where((path) => path.isNotEmpty)
          .toList();
      if (paths.isNotEmpty) {
        try {
          await _client.storage.from('chat-media').remove(paths);
        } catch (error) {
          debugPrint('HomaGram channel attachment cleanup failed: $error');
        }
      }
      return;
    }

    await _client.rpc('delete_conversation_message', params: {'p_message_id': messageId});
    final own = attachments.where((row) => row['uploader_id'] == _userId).toList();
    for (final attachment in own) {
      final path = attachment['storage_path'] as String?;
      if (path == null) continue;
      try {
        await _client.storage.from('chat-media').remove([path]);
        await _client.from('message_attachments').delete()
            .eq('id', attachment['id'] as String)
            .eq('uploader_id', _userId);
      } catch (error) {
        debugPrint('HomaGram attachment cleanup failed after message deletion: $error');
      }
    }
  }

  static Future<void> toggleMessageStar(String messageId) async {
    await _client.rpc('toggle_message_star', params: {'p_message_id': messageId});
  }

  static Future<void> pinMessage(String messageId) async {
    await _client.rpc('pin_conversation_message', params: {'p_message_id': messageId});
  }

  static Future<void> unpinMessage(String messageId) async {
    await _client.rpc('unpin_conversation_message', params: {'p_message_id': messageId});
  }

  static Future<void> forwardTextMessage(String messageId, String targetConversationId) async {
    await _client.rpc('forward_text_message', params: {
      'p_message_id': messageId,
      'p_target_conversation_id': targetConversationId,
    });
  }

  static Future<List<Map<String, dynamic>>> loadStarredMessages(String conversationId) async {
    final stars = await _client.from('message_stars')
      .select('message_id').eq('user_id', _userId);
    final ids = stars.map((row) => row['message_id'] as String).toList();
    if (ids.isEmpty) return [];
    final messages = await _client.from('messages')
      .select('id,sender_id,body,message_type,created_at,deleted_at')
      .eq('conversation_id', conversationId).isFilter('deleted_at', null)
      .inFilter('id', ids).order('created_at', ascending: false);
    return messages.map((row) => <String, dynamic>{'messages': Map<String, dynamic>.from(row)}).toList();
  }

  static Future<int> recordChannelMessageView(String messageId) async {
    final result = await _client.rpc('record_channel_message_view', params: {
      'p_message_id': messageId,
    });
    return (result as num).toInt();
  }

  static RealtimeChannel watchChannelMessageViewCounts(
    String conversationId,
    void Function(Map<String, dynamic>) onUpdate,
  ) {
    return _client
        .channel(
          'channel:$conversationId:message-views',
          opts: const RealtimeChannelConfig(private: true),
        )
        .onBroadcast(
          event: 'channel_message_view_count_updated',
          callback: (payload) {
            final raw = payload['payload'] is Map
                ? payload['payload'] as Map
                : payload;
            onUpdate(Map<String, dynamic>.from(raw));
          },
        )
        .subscribe();
  }

  static Future<void> markConversationRead(String conversationId) async {
    final rows = await _client
        .from('messages')
        .select('id')
        .eq('conversation_id', conversationId)
        .neq('sender_id', _userId)
        .isFilter('deleted_at', null)
        .order('created_at', ascending: false)
        .limit(200);
    if (rows.isEmpty) return;
    final ids = rows.map((row) => row['id'] as String).toList();
    final existing = await _client
        .from('message_receipts')
        .select('message_id')
        .eq('user_id', _userId)
        .inFilter('message_id', ids);
    final existingIds = existing.map((row) => row['message_id'] as String).toSet();
    final now = DateTime.now().toUtc().toIso8601String();
    if (existingIds.isNotEmpty) {
      await _client.from('message_receipts')
          .update({'read_at': now})
          .eq('user_id', _userId)
          .isFilter('read_at', null)
          .inFilter('message_id', existingIds.toList());
    }
    final missing = ids.where((id) => !existingIds.contains(id)).toList();
    if (missing.isNotEmpty) {
      await _client.from('message_receipts').insert(missing.map((id) => {
        'message_id': id,
        'user_id': _userId,
        'delivered_at': now,
        'read_at': now,
      }).toList());
    }
  }

  static Future<void> toggleReaction(String messageId, String emoji) async {
    final existing = await _client
        .from('message_reactions')
        .select('message_id')
        .eq('message_id', messageId)
        .eq('user_id', _userId)
        .eq('emoji', emoji)
        .maybeSingle();
    if (existing != null) {
      await _client.from('message_reactions')
          .delete()
          .eq('message_id', messageId)
          .eq('user_id', _userId)
          .eq('emoji', emoji);
    } else {
      await _client.from('message_reactions').insert({
        'message_id': messageId,
        'user_id': _userId,
        'emoji': emoji,
      });
    }
  }

  static Future<List<Map<String, dynamic>>> loadReactions(String messageId) async {
    final rows = await _client
        .from('message_reactions')
        .select('emoji,user_id')
        .eq('message_id', messageId);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  static RealtimeChannel watchInbox(void Function() onChange) {
    return _client
        .channel('homagram-inbox-$_userId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'messages',
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'conversations',
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'message_receipts',
          callback: (_) => onChange(),
        )
        .subscribe();
  }

  static RealtimeChannel watchConversation(
    String conversationId,
    void Function() onChange,
  ) {
    return _client
        .channel('homagram-conversation-$conversationId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'conversation_id',
            value: conversationId,
          ),
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'message_reactions',
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'message_receipts',
          callback: (_) => onChange(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'message_attachments',
          callback: (_) => onChange(),
        )
        .subscribe();
  }


  static Future<void> updatePresence(bool online) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await _client.from('user_presence').upsert({
      'user_id': _userId, 'is_online': online,
      'last_seen_at': now, 'updated_at': now,
    }, onConflict: 'user_id');
  }

  static Future<List<Map<String, dynamic>>> loadConversationPresence(String conversationId) async {
    final members = await _client.from('conversation_members')
        .select('user_id').eq('conversation_id', conversationId)
        .isFilter('left_at', null).neq('user_id', _userId);
    if (members.isEmpty) return [];
    final ids = members.map((row) => row['user_id'] as String).toList();
    final rows = await _client.from('user_presence')
        .select('user_id,is_online,last_seen_at').inFilter('user_id', ids);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  static RealtimeChannel watchPresence(void Function() onChange) {
    return _client.channel('homagram-presence-$_userId')
        .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public',
          table: 'user_presence', callback: (_) => onChange())
        .subscribe();
  }

  static Future<void> removeChannel(RealtimeChannel channel) async {
    await _client.removeChannel(channel);
  }

  static Future<List<Map<String, dynamic>>> searchPublicCommunities({
    String query = '',
    String kind = 'all',
    int limit = 30,
    int offset = 0,
  }) async {
    final rows = await _client.rpc('search_public_communities', params: {
      'p_query': query.trim(),
      'p_kind': kind,
      'p_limit': limit,
      'p_offset': offset,
    });
    return (rows as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<String> createPublicGroup({
    required String title,
    required String slug,
    required String description,
    required List<String> memberIds,
  }) async {
    final result = await _client.rpc('create_public_group', params: {
      'p_title': title.trim(),
      'p_slug': slug.trim().toLowerCase(),
      'p_description': description.trim(),
      'p_member_ids': memberIds,
    });
    return result as String;
  }

  static Future<void> joinPublicGroup(String conversationId) async {
    await _client.rpc('join_public_group', params: {
      'p_conversation_id': conversationId,
    });
  }

  static Future<void> updateGroupDiscoverySettings({
    required String conversationId,
    required bool isPublic,
    String? slug,
    String description = '',
  }) async {
    await _client.rpc('update_group_discovery_settings', params: {
      'p_conversation_id': conversationId,
      'p_is_public': isPublic,
      'p_slug': slug?.trim().toLowerCase(),
      'p_description': description.trim(),
    });
  }

  static Future<String> createChannel({
    required String title,
    required String slug,
    required String description,
    bool isPublic = true,
  }) async {
    final result = await _client.rpc('create_channel', params: {
      'p_title': title.trim(),
      'p_slug': slug.trim().toLowerCase(),
      'p_description': description.trim(),
      'p_is_public': isPublic,
    });
    return result as String;
  }

  static Future<void> joinPublicChannel(String conversationId) async {
    await _client.rpc('join_public_channel', params: {
      'p_conversation_id': conversationId,
    });
  }

  static Future<String> createChannelInvite(
    String conversationId, {
    int expiresInHours = 168,
    int maxUses = 100,
  }) async {
    final result = await _client.rpc('create_channel_invite', params: {
      'p_conversation_id': conversationId,
      'p_expires_in_hours': expiresInHours,
      'p_max_uses': maxUses,
    });
    return result as String;
  }

  static Future<List<Map<String, dynamic>>> loadChannelInvites(
    String conversationId,
  ) async {
    final rows = await _client.rpc('list_channel_invites', params: {
      'p_conversation_id': conversationId,
    });
    return (rows as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  static Future<void> revokeChannelInvite(String inviteId) async {
    await _client.rpc('revoke_channel_invite', params: {
      'p_invite_id': inviteId,
    });
  }

  static Future<String> joinChannelByInvite(String token) async {
    final result = await _client.rpc('join_channel_by_invite', params: {
      'p_token': token.trim().toLowerCase(),
    });
    return result as String;
  }

  static Future<void> updateChannelMemberPermissions({
    required String conversationId,
    required bool membersCanPost,
    required bool membersCanSendMedia,
  }) async {
    await _client.rpc('update_channel_member_permissions', params: {
      'p_conversation_id': conversationId,
      'p_members_can_post': membersCanPost,
      'p_members_can_send_media': membersCanSendMedia,
    });
  }

  static Future<void> transferChannelOwnership({
    required String conversationId,
    required String newOwnerUserId,
  }) async {
    await _client.rpc('transfer_channel_ownership', params: {
      'p_conversation_id': conversationId,
      'p_new_owner': newOwnerUserId,
    });
  }

  static Future<List<Map<String, dynamic>>> loadChannelAuditLogs(
    String conversationId,
  ) async {
    final rows = await _client
        .from('channel_audit_logs')
        .select('id,actor_id,target_user_id,action,metadata,created_at')
        .eq('conversation_id', conversationId)
        .order('created_at', ascending: false)
        .limit(100);
    final logs = rows.map((row) => Map<String, dynamic>.from(row)).toList();
    final ids = <String>{
      for (final row in logs)
        if (row['actor_id'] is String) row['actor_id'] as String,
      for (final row in logs)
        if (row['target_user_id'] is String) row['target_user_id'] as String,
    }.toList();
    if (ids.isEmpty) return logs;
    final profiles = await _client
        .from('profiles')
        .select('id,username,display_name')
        .inFilter('id', ids);
    final byId = {
      for (final profile in profiles)
        profile['id'] as String: Map<String, dynamic>.from(profile),
    };
    for (final row in logs) {
      final actor = byId[row['actor_id']];
      final target = byId[row['target_user_id']];
      row['actor_label'] = actor == null
          ? null
          : (actor['display_name'] as String?)?.trim().isNotEmpty == true
              ? actor['display_name']
              : '@${actor['username']}';
      row['target_label'] = target == null
          ? null
          : (target['display_name'] as String?)?.trim().isNotEmpty == true
              ? target['display_name']
              : '@${target['username']}';
    }
    return logs;
  }

  static Future<Map<String, dynamic>> loadChannelEngagementSettings(
    String conversationId,
  ) async {
    final result = await _client.rpc('get_channel_engagement_settings', params: {
      'p_conversation_id': conversationId,
    });
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<void> updateChannelEngagementSettings({
    required String conversationId,
    required String welcomeMessage,
    required bool reactionsEnabled,
    required List<String> allowedReactions,
  }) async {
    await _client.rpc('update_channel_engagement_settings', params: {
      'p_conversation_id': conversationId,
      'p_welcome_message': welcomeMessage,
      'p_reactions_enabled': reactionsEnabled,
      'p_allowed_reactions': allowedReactions,
    });
  }

  static Future<String> loadChannelTitle(String conversationId) async {
    final row = await _client.from('conversations')
        .select('title').eq('id', conversationId).single();
    return (row['title'] as String?)?.trim().isNotEmpty == true
        ? row['title'] as String
        : '';
  }

}
