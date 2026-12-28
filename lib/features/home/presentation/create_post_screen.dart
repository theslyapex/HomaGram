import 'package:homagram/app/presentation/homagram_branding.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_thumbnail/video_thumbnail.dart';
import 'package:video_player/video_player.dart';

import '../../../app/theme/app_theme.dart';
import '../../auth/data/auth_service.dart';
import 'video_trim_screen.dart';
import '../data/supabase_resumable_upload.dart';

class CreatePostScreen extends StatefulWidget {
  const CreatePostScreen({this.initialReel = false, super.key});
  final bool initialReel;
  @override
  State<CreatePostScreen> createState() => _CreatePostScreenState();
}

class _CreatePostScreenState extends State<CreatePostScreen> {
  AppLocalizations get _t => AppLocalizations.of(context)!;
  final _caption = TextEditingController();
  final _picker = ImagePicker();
  XFile? _media;
  String? _mediaType;
  Uint8List? _coverBytes;
  double? _videoAspectRatio;
  bool _posting = false, _editing = false;
  double _uploadProgress = 0;
  Timer? _mentionTimer;
  Timer? _hashtagTimer;
  List<String> _hashtagSuggestions = [];
  int _hashtagStart = 0;
  String _hashtagQuery = '';
  List<Map<String, dynamic>> _mentionSuggestions = [];
  final Map<String, Map<String, dynamic>> _selectedMentions = {};
  int _mentionStart = 0;
  String _mentionQuery = '';
  bool get _isReel => _mediaType == 'video';

  @override
  void dispose() { _mentionTimer?.cancel(); _hashtagTimer?.cancel(); _caption.dispose(); super.dispose(); }

  void _searchMentions(String value) {
    _mentionTimer?.cancel();
    final caret = _caption.selection.baseOffset;
    if (caret < 0 || caret > value.length) { setState(() => _mentionSuggestions = []); return; }
    final prefix = value.substring(0, caret);
    final at = prefix.lastIndexOf('@');
    if (at < 0 || (at > 0 && !prefix[at - 1].trim().isEmpty)) {
      if (_mentionSuggestions.isNotEmpty) setState(() => _mentionSuggestions = []);
      _mentionQuery = ''; return;
    }
    final query = prefix.substring(at + 1);
    if (query.length > 24 || query.contains(' ') || query.contains('\n')) {
      setState(() => _mentionSuggestions = []); return;
    }
    _mentionStart = at;
    _mentionQuery = query;
    if (query.isEmpty) { setState(() => _mentionSuggestions = []); return; }
    _mentionTimer = Timer(const Duration(milliseconds: 300), () async {
      try {
        final client = AuthService.client;
        final currentId = client.auth.currentUser?.id;
        final rows = await client.from('profiles').select('id,username,display_name,avatar_path')
          .ilike('username', query + '%').neq('id', currentId ?? '').order('username').limit(7);
        final users = List<Map<String, dynamic>>.from(rows);
        await Future.wait(users.map((user) async {
          final avatar = user['avatar_path'] as String?;
          if (avatar == null || avatar.isEmpty) return;
          try { user['avatar_url'] = await client.storage.from('avatars').createSignedUrl(avatar, 900); } catch (_) {}
        }));
        if (!mounted || _mentionQuery != query) return;
        setState(() => _mentionSuggestions = users);
      } catch (_) { if (mounted && _mentionQuery == query) setState(() => _mentionSuggestions = []); }
    });
  }

  void _onCaptionChanged(String value) {
    _searchMentions(value);
    _searchHashtags(value);
  }

  void _searchHashtags(String value) {
    _hashtagTimer?.cancel();
    final caret = _caption.selection.baseOffset;
    if (caret < 0 || caret > value.length) {
      if (_hashtagSuggestions.isNotEmpty) setState(() => _hashtagSuggestions = []);
      return;
    }
    final prefix = value.substring(0, caret);
    final hash = prefix.lastIndexOf('#');
    if (hash < 0 || (hash > 0 && !RegExp(r'[\\s\\(\\[\\{]').hasMatch(prefix[hash - 1]))) {
      if (_hashtagSuggestions.isNotEmpty) setState(() => _hashtagSuggestions = []);
      _hashtagQuery = '';
      return;
    }
    final query = prefix.substring(hash + 1);
    if (query.contains(RegExp(r'\\s')) || query.length > 40 ||
        !RegExp(r'^[\\p{L}\\p{N}_]*
    final caret = _caption.selection.baseOffset;
    if (caret < 0) return;
    final start = _mentionStart.clamp(0, caret).toInt();
    final username = user['username'] as String;
    final nextText = _caption.text.replaceRange(start, caret, '@' + username + ' ');
    _caption.value = TextEditingValue(text: nextText, selection: TextSelection.collapsed(offset: start + username.length + 2));
    setState(() { _selectedMentions[user['id'] as String] = user; _mentionSuggestions = []; _mentionQuery = ''; });
  }

  Widget _mentionSuggestionsPanel() {
    if (_mentionSuggestions.isEmpty) return const SizedBox.shrink();
    return Card(margin: const EdgeInsets.only(top: 6), clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: _mentionSuggestions.map((user) => ListTile(
        dense: true,
        leading: CircleAvatar(radius: 19, backgroundImage: user['avatar_url'] == null ? null : NetworkImage(user['avatar_url'] as String),
          child: user['avatar_url'] == null ? const Icon(Icons.person_outline_rounded, size: 19) : null),
        title: Text(user['display_name'] as String? ?? user['username'] as String),
        subtitle: Text('@' + (user['username'] as String), textDirection: TextDirection.ltr),
        onTap: () => _insertMention(user),
      )).toList()));
  }

  Widget _selectedMentionPreview() {
    if (_selectedMentions.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.people_alt_outlined, size: 16, color: HomaGramTheme.turquoise),
            const SizedBox(width: 7),
            Text('پیش‌نمایش افراد منشن‌شده',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .72))),
          ]),
          const SizedBox(height: 9),
          Wrap(
            spacing: 9,
            runSpacing: 9,
            children: _selectedMentions.entries.map((entry) {
              final user = entry.value;
              final avatar = user['avatar_url'] as String?;
              final username = (user['username'] ?? '').toString();
              final displayName = (user['display_name'] ?? username).toString();
              return Container(
                width: 250,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .72),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .48)),
                  boxShadow: [
                    BoxShadow(color: HomaGramTheme.navy.withValues(alpha: .07),
                      blurRadius: 12, offset: const Offset(0, 4)),
                  ],
                ),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(colors: [HomaGramTheme.turquoise, HomaGramTheme.royalPurple]),
                    ),
                    child: CircleAvatar(
                      radius: 22,
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      backgroundImage: avatar == null ? null : NetworkImage(avatar),
                      child: avatar == null ? const Icon(Icons.person_outline_rounded, size: 21) : null,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 3),
                      Text('@$username', textDirection: TextDirection.ltr,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10,
                          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .62))),
                    ],
                  )),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                    padding: EdgeInsets.zero,
                    tooltip: 'حذف منشن',
                    onPressed: () => setState(() => _selectedMentions.remove(entry.key)),
                    icon: const Icon(Icons.close_rounded, size: 17),
                  ),
                ]),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  void _notice(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text, textAlign: TextAlign.center),
      backgroundColor: error ? Theme.of(context).colorScheme.error : null,
    ));
  }

  Future<void> _chooseMedia(bool video) async {
    if (_editing || _posting) return;
    setState(() => _editing = true);
    try {
      final picked = video
          ? await _picker.pickVideo(source: ImageSource.gallery, maxDuration: const Duration(minutes: 5))
          : await _picker.pickImage(source: ImageSource.gallery, maxWidth: 2400, maxHeight: 2400, imageQuality: 95);
      if (picked == null || !mounted) return;
      final edited = video ? await _trimVideo(picked) : await _cropImage(picked);
      if (edited != null && mounted) await _acceptMedia(edited, video ? 'video' : 'image');
    } catch (error) {
      _notice(_t.createSelectMediaFailed(error.toString()), error: true);
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<XFile?> _cropImage(XFile file, {double? aspectRatio}) async {
    final ratioX = aspectRatio == null ? null : (aspectRatio * 1000).round().clamp(1, 10000).toDouble();
    final ratioY = aspectRatio == null ? null : 1000.0;
    final cropped = await ImageCropper().cropImage(
      sourcePath: file.path, maxWidth: 1920, maxHeight: 1920,
      aspectRatio: aspectRatio == null
          ? null
          : CropAspectRatio(ratioX: ratioX!, ratioY: ratioY!),
      compressFormat: ImageCompressFormat.jpg, compressQuality: 88,
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: _t.createSelectCoverFrame, toolbarColor: HomaGramTheme.navy,
          toolbarWidgetColor: Colors.white, backgroundColor: Colors.black,
          activeControlsWidgetColor: HomaGramTheme.turquoise,
          initAspectRatio: CropAspectRatioPreset.original, lockAspectRatio: aspectRatio != null,
          aspectRatioPresets: aspectRatio == null
              ? [CropAspectRatioPreset.original, CropAspectRatioPreset.square,
                  CropAspectRatioPreset.ratio3x2, CropAspectRatioPreset.ratio4x3, CropAspectRatioPreset.ratio16x9]
              : [CropAspectRatioPreset.original],
        ),
        IOSUiSettings(
          title: _t.createSelectCoverFrame, doneButtonTitle: _t.createConfirm, cancelButtonTitle: _t.createCancel,
          aspectRatioLockEnabled: aspectRatio != null,
          resetAspectRatioEnabled: aspectRatio == null,
          aspectRatioPresets: aspectRatio == null
              ? [CropAspectRatioPreset.original, CropAspectRatioPreset.square,
                  CropAspectRatioPreset.ratio3x2, CropAspectRatioPreset.ratio4x3, CropAspectRatioPreset.ratio16x9]
              : [CropAspectRatioPreset.original],
        ),
      ],
    );
    return cropped == null ? null : XFile(cropped.path, mimeType: 'image/jpeg');
  }

  Future<XFile?> _trimVideo(XFile file) async {
    final path = await Navigator.of(context).push<String>(MaterialPageRoute<String>(
      builder: (_) => VideoTrimScreen(file: File(file.path)),
    ));
    return path == null ? null : XFile(path, mimeType: 'video/mp4');
  }

  Future<void> _acceptMedia(XFile file, String type) async {
    final name = file.name.toLowerCase(), mime = file.mimeType ?? '';
    final allowed = type == 'video'
        ? mime == 'video/mp4' || mime == 'video/quicktime' || name.endsWith('.mp4') || name.endsWith('.mov')
        : mime == 'image/jpeg' || mime == 'image/png' || mime == 'image/webp' ||
            RegExp(r'\.(jpe?g|png|webp)$').hasMatch(name);
    if (!allowed) { _notice(_t.createUnsupportedFormat, error: true); return; }
    final size = await file.length();
    if (size > (type == 'video' ? 50 : 15) * 1024 * 1024) {
      _notice(type == 'video' ? _t.createVideoSizeLimit : _t.createImageSizeLimit, error: true);
      return;
    }
    Uint8List? cover;
    double? videoAspectRatio;
    if (type == 'video') {
      final controller = VideoPlayerController.file(File(file.path));
      try {
        await controller.initialize();
        videoAspectRatio = controller.value.aspectRatio;
        if (!videoAspectRatio.isFinite || videoAspectRatio <= 0) {
          throw StateError('Invalid video dimensions');
        }
      } finally {
        await controller.dispose();
      }
      cover = await VideoThumbnail.thumbnailData(
        video: file.path, imageFormat: ImageFormat.JPEG, maxWidth: 900, quality: 88, timeMs: 1000,
      );
      if (cover == null) { _notice(_t.createVideoPreviewFailed, error: true); return; }
    }
    if (mounted) setState(() {
      _media = file;
      _mediaType = type;
      _coverBytes = cover;
      _videoAspectRatio = videoAspectRatio;
    });
  }

  Future<void> _editSelectedMedia() async {
    final current = _media, type = _mediaType;
    if (current == null || type == null || _editing || _posting) return;
    setState(() => _editing = true);
    try {
      final edited = type == 'image' ? await _cropImage(current) : await _trimVideo(current);
      if (edited != null && mounted) await _acceptMedia(edited, type);
    } catch (error) { _notice(_t.createMediaEditFailed(error.toString()), error: true); }
    finally { if (mounted) setState(() => _editing = false); }
  }

  Future<void> _chooseCoverFromGallery() async {
    if (!_isReel || _editing || _posting) return;
    setState(() => _editing = true);
    try {
      final picked = await _picker.pickImage(source: ImageSource.gallery, maxWidth: 1800, maxHeight: 2400, imageQuality: 94);
      if (picked == null) return;
      final ratio = _videoAspectRatio;
      if (ratio == null || !ratio.isFinite || ratio <= 0) {
        _notice(_t.createVideoPreviewFailed, error: true);
        return;
      }
      final cropped = await _cropImage(picked, aspectRatio: ratio);
      if (cropped == null) return;
      final bytes = await cropped.readAsBytes();
      if (bytes.length > 15 * 1024 * 1024) { _notice(_t.createCoverLimit, error: true); return; }
      if (mounted) setState(() => _coverBytes = bytes);
    } catch (error) { _notice(_t.createCoverSelectFailed(error.toString()), error: true); }
    finally { if (mounted) setState(() => _editing = false); }
  }

  Future<void> _chooseVideoFrame() async {
    final media = _media;
    if (media == null || !_isReel || _editing || _posting) return;
    setState(() => _editing = true);
    VideoPlayerController? controller;
    try {
      controller = VideoPlayerController.file(File(media.path));
      await controller.initialize();
      final previewAspectRatio = _videoAspectRatio ?? controller.value.aspectRatio;
      final durationMs = controller.value.duration.inMilliseconds;
      if (durationMs <= 0 || !mounted) return;
      int selectedMs = (durationMs ~/ 10).clamp(0, durationMs), requestId = 0;
      Uint8List? preview;
      int? previewMs;
      bool isRendering = false;
      String? renderError;
      preview = await VideoThumbnail.thumbnailData(
        video: media.path,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 900,
        quality: 90,
        timeMs: selectedMs,
      );
      if (preview != null) previewMs = selectedMs;

      Future<void> render(int ms, StateSetter update) async {
        final token = ++requestId;
        update(() {
          isRendering = true;
          renderError = null;
        });
        try {
          final bytes = await VideoThumbnail.thumbnailData(
            video: media.path,
            imageFormat: ImageFormat.JPEG,
            maxWidth: 900,
            quality: 90,
            timeMs: ms,
          );
          if (token == requestId) {
            update(() {
              if (bytes != null) {
                preview = bytes;
                previewMs = ms;
              } else {
                renderError = _t.createExtractFrameFailed;
              }
              isRendering = false;
            });
          }
        } catch (_) {
          if (token == requestId) {
            update(() {
              renderError = _t.createFramePreviewFailed;
              isRendering = false;
            });
          }
        }
      }
      final selected = await showModalBottomSheet<Uint8List>(
        context: context, isScrollControlled: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
        builder: (sheetContext) => StatefulBuilder(builder: (context, update) {
          return SafeArea(child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 42, height: 4, decoration: BoxDecoration(
                color: Theme.of(context).dividerColor, borderRadius: BorderRadius.circular(9))),
              const SizedBox(height: 18),
              Text(_t.createSelectCoverFrame, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              const SizedBox(height: 14),
              ClipRRect(borderRadius: BorderRadius.circular(18), child: AspectRatio(
                aspectRatio: previewAspectRatio,
                child: preview == null || previewMs != selectedMs
                    ? const ColoredBox(
                        color: Colors.black12,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : Image.memory(preview!, fit: BoxFit.cover))),
              const SizedBox(height: 8),
              Text(
                isRendering ? _t.createFrameExtracting : _t.createVideoTime((selectedMs / 1000).toStringAsFixed(2)),
                style: Theme.of(context).textTheme.labelSmall,
              ),
              if (renderError != null) ...[
                const SizedBox(height: 5),
                Text(renderError!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 11)),
              ],
              const SizedBox(height: 8),
              Row(children: [
                const Icon(Icons.movie_outlined, size: 18),
                Expanded(child: Slider(
                  value: selectedMs.toDouble(), min: 0, max: durationMs.toDouble(),
                  onChanged: (value) {
                    selectedMs = value.round();
                    update(() { isRendering = true; renderError = null; });
                    render(selectedMs, update);
                  },
                )),
                Text('${(selectedMs / 1000).toStringAsFixed(1)} ${_t.storySecondsUnit}', style: const TextStyle(fontSize: 11)),
              ]),
              SizedBox(width: double.infinity, child: HomaGramSpringPress(child: FilledButton(
                onPressed: preview == null || previewMs != selectedMs || isRendering
                    ? null : () => Navigator.pop(sheetContext, preview),
                child: Text(_t.createSelectThisFrame)))),
            ]),
          ));
        }),
      );
      requestId++;
      if (selected != null && mounted) setState(() => _coverBytes = selected);
    } catch (error) { _notice(_t.createFrameExtractFailed(error.toString()), error: true); }
    finally {
      await controller?.dispose();
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _publish() async {
    final caption = _caption.text.trim();
    if (widget.initialReel && !_isReel) {
      _notice(_t.createChooseVideoFirst, error: true);
      return;
    }
    if (_isReel && _coverBytes == null) { _notice(_t.createReelCoverRequired, error: true); return; }
    if (caption.isEmpty && _media == null) { _notice(_t.createContentRequired, error: true); return; }
    if (caption.length > 2200) { _notice(_t.createCaptionLimit, error: true); return; }
    setState(() { _posting = true; _uploadProgress = 0; });
    String? uploadedPath, uploadedCoverPath;
    try {
      final client = AuthService.client, user = AuthService.client.auth.currentUser;
      if (user == null) throw StateError(_t.createSessionInvalid);
      final profile = await client.from('profiles').select('username,display_name').eq('id', user.id).maybeSingle();
      final metadata = user.userMetadata ?? const <String, dynamic>{};
      final emailPrefix = user.email?.split('@').first;
      final username = (profile?['username'] as String?)?.trim().isNotEmpty == true
          ? (profile!['username'] as String).trim()
          : (metadata['username'] as String?)?.trim().isNotEmpty == true
              ? (metadata['username'] as String).trim()
              : (emailPrefix?.trim().isNotEmpty == true ? emailPrefix!.trim() : 'user_${user.id.substring(0, 8)}');
      final displayName = (profile?['display_name'] as String?)?.trim().isNotEmpty == true
          ? (profile!['display_name'] as String).trim()
          : (metadata['full_name'] as String?)?.trim().isNotEmpty == true
              ? (metadata['full_name'] as String).trim()
              : username;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      if (_media != null) {
        final mime = _media!.mimeType ?? _mimeFromName(_media!.name, _mediaType!);
        final ext = _media!.name.contains('.') ? _media!.name.split('.').last.toLowerCase() : (_isReel ? 'mp4' : 'jpg');
        uploadedPath = '${user.id}/$stamp.$ext';
        if (_isReel) {
          const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
          const publishableKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
          final accessToken = client.auth.currentSession?.accessToken;
          if (supabaseUrl.isEmpty || publishableKey.isEmpty || accessToken == null) {
            throw StateError(_t.createSessionInvalid);
          }
          await SupabaseResumableUpload.upload(
            file: File(_media!.path),
            bucket: 'post-media',
            objectPath: uploadedPath,
            contentType: mime,
            projectUrl: supabaseUrl,
            publishableKey: publishableKey,
            accessToken: accessToken,
            onProgress: (progress) {
              if (mounted) setState(() => _uploadProgress = progress);
            },
          );
        } else {
          await client.storage.from('post-media').upload(uploadedPath, File(_media!.path),
            fileOptions: FileOptions(contentType: mime, upsert: false));
        }
      }
      if (_isReel && _coverBytes != null) {
        uploadedCoverPath = '${user.id}/${stamp}_cover.jpg';
        await client.storage.from('post-media').uploadBinary(uploadedCoverPath, _coverBytes!,
          fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: false));
      }
      await client.from('posts').insert({
        'author_id': user.id, 'author_username': username,
        'author_display_name': displayName, 'caption': caption,
        'media_path': uploadedPath, 'media_type': uploadedPath == null ? null : _mediaType,
        'is_reel': _isReel, 'cover_path': uploadedCoverPath,
      });
      if (mounted) Navigator.of(context).pop(true);
    } on StorageException catch (error) {
      await _removeUploaded(uploadedPath); await _removeUploaded(uploadedCoverPath);
      _notice(_t.createUploadFailed(error.message), error: true);
    } on PostgrestException catch (error) {
      await _removeUploaded(uploadedPath); await _removeUploaded(uploadedCoverPath);
      final detail = [error.message, if (error.code != null) _t.createErrorCode(error.code!),
        if (error.details != null) error.details.toString()].join(' • ');
      _notice(_t.createPublishFailed(detail), error: true);
    } catch (error) {
      await _removeUploaded(uploadedPath); await _removeUploaded(uploadedCoverPath);
      _notice(_t.createPublishFailed(error.toString()), error: true);
    } finally { if (mounted) setState(() => _posting = false); }
  }

  Future<void> _removeUploaded(String? path) async {
    if (path == null) return;
    try { await AuthService.client.storage.from('post-media').remove([path]); } catch (_) {}
  }

  String _mimeFromName(String name, String type) {
    final ext = name.split('.').last.toLowerCase();
    if (type == 'video') return ext == 'mov' ? 'video/quicktime' : 'video/mp4';
    if (ext == 'png') return 'image/png';
    if (ext == 'webp') return 'image/webp';
    return 'image/jpeg';
  }

  Widget _mediaPreview() {
    final isVideo = _isReel;
    return Container(
      decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(24), border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .2))),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AspectRatio(aspectRatio: isVideo ? (_videoAspectRatio ?? 9 / 16) : 4 / 5, child: Stack(fit: StackFit.expand, children: [
          if (isVideo && _coverBytes != null) Image.memory(_coverBytes!, fit: BoxFit.cover)
          else if (!isVideo) Image.file(File(_media!.path), fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image_outlined))),
          if (isVideo) const Center(child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 58)),
          Positioned(right: 12, top: 12, child: DecoratedBox(
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: .58), borderRadius: BorderRadius.circular(20)),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              child: Text(isVideo ? 'REEL' : 'POST', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w900))))),
        ])),
        Padding(padding: const EdgeInsets.fromLTRB(14, 12, 8, 10), child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(isVideo ? _t.createCoverReady : _t.createImageReady, style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 3),
            Text(_media!.name, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
          ])),
          HomaGramSpringPress(child: IconButton(onPressed: _posting || _editing ? null : _editSelectedMedia, icon: const Icon(Icons.tune_rounded))),
          HomaGramSpringPress(child: IconButton(onPressed: _posting || _editing ? null : () => setState(() {
            _media = null; _mediaType = null; _coverBytes = null; _videoAspectRatio = null;
          }), icon: const Icon(Icons.close_rounded))),
        ])),
        if (isVideo) Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), child: Row(children: [
          Expanded(child: HomaGramSpringPress(child: OutlinedButton.icon(onPressed: _posting || _editing ? null : _chooseVideoFrame,
            icon: const Icon(Icons.video_camera_back_outlined, size: 18), label: Text(_t.createChooseFrame)))),
          const SizedBox(width: 8),
          Expanded(child: HomaGramSpringPress(child: OutlinedButton.icon(onPressed: _posting || _editing ? null : _chooseCoverFromGallery,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18), label: Text(_t.createCoverFromGallery)))),
        ])),
      ]),
    );
  }

  Widget _pickerTile({required IconData icon, required String title, required String subtitle,
    required VoidCallback onTap, required Color accent}) => InkWell(
    onTap: _editing || _posting ? null : onTap, borderRadius: BorderRadius.circular(20),
    child: Container(padding: const EdgeInsets.all(16), decoration: BoxDecoration(
      color: Theme.of(context).cardTheme.color, borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .18))),
      child: Row(children: [
        Container(width: 48, height: 48, decoration: BoxDecoration(color: accent.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(15)), child: Icon(icon, color: accent, size: 25)),
        const SizedBox(width: 13),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 3), Text(subtitle, style: const TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
        ])),
        const Icon(Icons.arrow_forward_ios_rounded, size: 15, color: Color(0xFF8490A4)),
      ]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text((widget.initialReel || _isReel) ? _t.createReelTitle : _t.createPostTitle,
        style: const TextStyle(fontWeight: FontWeight.w900))),
      body: HomaGramEntrance(child: ListView(padding: const EdgeInsets.fromLTRB(18, 10, 18, 28), children: [
        Container(padding: const EdgeInsets.all(18), decoration: BoxDecoration(
          gradient: LinearGradient(colors: [HomaGramTheme.navy, HomaGramTheme.royalPurple.withValues(alpha: .94)],
            begin: Alignment.topRight, end: Alignment.bottomLeft), borderRadius: BorderRadius.circular(24)),
          child: Row(children: [
            const Icon(Icons.auto_awesome_rounded, color: Colors.white, size: 30), const SizedBox(width: 13),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_t.createPostHero,
                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text((widget.initialReel || _isReel) ? _t.createReelAuto : _t.createPostIntro,
                style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.6)),
            ])),
          ])),
        const SizedBox(height: 20),
        if (_media == null) ...[
          Text(_t.createChooseContent, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
          const SizedBox(height: 11),
          if (!widget.initialReel) ...[
            _pickerTile(icon: Icons.photo_library_outlined, title: _t.createPublishImage,
              subtitle: _t.createChooseImageHint,
              onTap: () => _chooseMedia(false), accent: HomaGramTheme.turquoise),
            const SizedBox(height: 10),
          ],
          _pickerTile(icon: Icons.movie_creation_outlined, title: _t.createBuildReel,
            subtitle: _t.createReelHint,
            onTap: () => _chooseMedia(true), accent: HomaGramTheme.royalPurple),
          if (!widget.initialReel) ...[
            const SizedBox(height: 10),
            Container(padding: const EdgeInsets.all(15), decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: .55), borderRadius: BorderRadius.circular(18)),
              child: Row(children: [ 
                Icon(Icons.text_fields_rounded, color: HomaGramTheme.turquoise), SizedBox(width: 10),
                Expanded(child: Text(_t.createTextPostHint,
                  style: TextStyle(fontSize: 11, height: 1.7))),
              ])),
          ],
        ] else _mediaPreview(),
        const SizedBox(height: 22),
        Text(_t.createCaption, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
        const SizedBox(height: 9),
        TextField(controller: _caption, maxLength: 2200, minLines: 4, maxLines: 8,
          onChanged: _onCaptionChanged,
          textDirection: TextDirection.rtl,
          decoration: InputDecoration(hintText: _t.createCaptionHint,
            filled: true, fillColor: colors.surfaceContainerHighest.withValues(alpha: .42),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
            alignLabelWithHint: true)),
        _hashtagSuggestionsPanel(),
        _mentionSuggestionsPanel(),
        _selectedMentionPreview(),
        if (_editing) ...[
          const SizedBox(height: 12), const LinearProgressIndicator(), const SizedBox(height: 7),
          Text(_t.createPreparingMedia, textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
        ],
        const SizedBox(height: 10),
        Text(_t.createVideoReelNote,
          textAlign: TextAlign.center, style: TextStyle(fontSize: 11, height: 1.7, color: Color(0xFF8490A4))),
        if (_posting && _isReel) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(value: _uploadProgress, minHeight: 7),
          ),
          const SizedBox(height: 6),
          Text('${(_uploadProgress * 100).round()}%',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ],
        const SizedBox(height: 18),
        SizedBox(height: 54, child: HomaGramSpringPress(child: FilledButton.icon(
          onPressed: _posting || _editing ? null : _publish,
          icon: _posting ? const SizedBox(width: 18, height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.publish_rounded),
          label: Text(_posting ? _t.createPublishing : (widget.initialReel || _isReel) ? _t.createPublishReel : _t.createPublishPost,
            style: const TextStyle(fontWeight: FontWeight.w900)),
          style: FilledButton.styleFrom(backgroundColor: _isReel ? HomaGramTheme.royalPurple : HomaGramTheme.turquoise,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17))),
        ))),
      ])),
    );
  }
}
, unicode: true).hasMatch(query)) {
      setState(() => _hashtagSuggestions = []);
      return;
    }
    _hashtagStart = hash;
    _hashtagQuery = query.toLowerCase();
    _hashtagTimer = Timer(const Duration(milliseconds: 280), () async {
      try {
        final rows = await AuthService.client.from('posts')
          .select('caption').eq('is_public', true)
          .order('created_at', ascending: false).limit(80);
        final counts = <String, int>{};
        final pattern = RegExp(r'#[\\p{L}\\p{N}_]{2,}', unicode: true);
        for (final row in rows) {
          final caption = row['caption'] as String? ?? '';
          for (final match in pattern.allMatches(caption)) {
            final tag = match.group(0)!;
            final normalized = tag.substring(1).toLowerCase();
            if (query.isEmpty || normalized.startsWith(query)) {
              counts[tag] = (counts[tag] ?? 0) + 1;
            }
          }
        }
        final suggestions = counts.keys.toList()
          ..sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));
        if (!mounted || _hashtagQuery != query.toLowerCase()) return;
        setState(() => _hashtagSuggestions = suggestions.take(6).toList());
      } catch (_) {
        if (mounted && _hashtagQuery == query.toLowerCase()) {
          setState(() => _hashtagSuggestions = []);
        }
      }
    });
  }

  void _insertHashtag(String tag) {
    final caret = _caption.selection.baseOffset;
    if (caret < 0) return;
    final start = _hashtagStart.clamp(0, caret).toInt();
    final nextText = _caption.text.replaceRange(start, caret, '$tag ');
    _caption.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + tag.length + 1),
    );
    setState(() {
      _hashtagSuggestions = [];
      _hashtagQuery = '';
    });
  }

  Widget _hashtagSuggestionsPanel() {
    if (_hashtagSuggestions.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 6),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 5),
          child: Row(children: [
            Icon(Icons.tag_rounded, size: 17, color: colors.primary),
            const SizedBox(width: 7),
            Text('هشتگ‌های پرکاربرد', style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w800, color: colors.onSurfaceVariant)),
          ]),
        ),
        ..._hashtagSuggestions.map((tag) => ListTile(
          dense: true,
          leading: CircleAvatar(
            radius: 16,
            backgroundColor: colors.primaryContainer,
            child: Icon(Icons.tag_rounded, size: 17, color: colors.onPrimaryContainer),
          ),
          title: Text(tag, textDirection: TextDirection.ltr,
            style: TextStyle(color: colors.primary, fontWeight: FontWeight.w800)),
          subtitle: const Text('افزودن به کپشن'),
          onTap: () => _insertHashtag(tag),
        )),
      ]),
    );
  }

  void _insertMention(Map<String, dynamic> user) {
    final caret = _caption.selection.baseOffset;
    if (caret < 0) return;
    final start = _mentionStart.clamp(0, caret).toInt();
    final username = user['username'] as String;
    final nextText = _caption.text.replaceRange(start, caret, '@' + username + ' ');
    _caption.value = TextEditingValue(text: nextText, selection: TextSelection.collapsed(offset: start + username.length + 2));
    setState(() { _selectedMentions[user['id'] as String] = user; _mentionSuggestions = []; _mentionQuery = ''; });
  }

  Widget _mentionSuggestionsPanel() {
    if (_mentionSuggestions.isEmpty) return const SizedBox.shrink();
    return Card(margin: const EdgeInsets.only(top: 6), clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: _mentionSuggestions.map((user) => ListTile(
        dense: true,
        leading: CircleAvatar(radius: 19, backgroundImage: user['avatar_url'] == null ? null : NetworkImage(user['avatar_url'] as String),
          child: user['avatar_url'] == null ? const Icon(Icons.person_outline_rounded, size: 19) : null),
        title: Text(user['display_name'] as String? ?? user['username'] as String),
        subtitle: Text('@' + (user['username'] as String), textDirection: TextDirection.ltr),
        onTap: () => _insertMention(user),
      )).toList()));
  }

  Widget _selectedMentionPreview() {
    if (_selectedMentions.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.people_alt_outlined, size: 16, color: HomaGramTheme.turquoise),
            const SizedBox(width: 7),
            Text('پیش‌نمایش افراد منشن‌شده',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .72))),
          ]),
          const SizedBox(height: 9),
          Wrap(
            spacing: 9,
            runSpacing: 9,
            children: _selectedMentions.entries.map((entry) {
              final user = entry.value;
              final avatar = user['avatar_url'] as String?;
              final username = (user['username'] ?? '').toString();
              final displayName = (user['display_name'] ?? username).toString();
              return Container(
                width: 250,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .72),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .48)),
                  boxShadow: [
                    BoxShadow(color: HomaGramTheme.navy.withValues(alpha: .07),
                      blurRadius: 12, offset: const Offset(0, 4)),
                  ],
                ),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(colors: [HomaGramTheme.turquoise, HomaGramTheme.royalPurple]),
                    ),
                    child: CircleAvatar(
                      radius: 22,
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      backgroundImage: avatar == null ? null : NetworkImage(avatar),
                      child: avatar == null ? const Icon(Icons.person_outline_rounded, size: 21) : null,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 3),
                      Text('@$username', textDirection: TextDirection.ltr,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10,
                          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .62))),
                    ],
                  )),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                    padding: EdgeInsets.zero,
                    tooltip: 'حذف منشن',
                    onPressed: () => setState(() => _selectedMentions.remove(entry.key)),
                    icon: const Icon(Icons.close_rounded, size: 17),
                  ),
                ]),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  void _notice(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text, textAlign: TextAlign.center),
      backgroundColor: error ? Theme.of(context).colorScheme.error : null,
    ));
  }

  Future<void> _chooseMedia(bool video) async {
    if (_editing || _posting) return;
    setState(() => _editing = true);
    try {
      final picked = video
          ? await _picker.pickVideo(source: ImageSource.gallery, maxDuration: const Duration(minutes: 5))
          : await _picker.pickImage(source: ImageSource.gallery, maxWidth: 2400, maxHeight: 2400, imageQuality: 95);
      if (picked == null || !mounted) return;
      final edited = video ? await _trimVideo(picked) : await _cropImage(picked);
      if (edited != null && mounted) await _acceptMedia(edited, video ? 'video' : 'image');
    } catch (error) {
      _notice(_t.createSelectMediaFailed(error.toString()), error: true);
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<XFile?> _cropImage(XFile file, {double? aspectRatio}) async {
    final ratioX = aspectRatio == null ? null : (aspectRatio * 1000).round().clamp(1, 10000).toDouble();
    final ratioY = aspectRatio == null ? null : 1000.0;
    final cropped = await ImageCropper().cropImage(
      sourcePath: file.path, maxWidth: 1920, maxHeight: 1920,
      aspectRatio: aspectRatio == null
          ? null
          : CropAspectRatio(ratioX: ratioX!, ratioY: ratioY!),
      compressFormat: ImageCompressFormat.jpg, compressQuality: 88,
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: _t.createSelectCoverFrame, toolbarColor: HomaGramTheme.navy,
          toolbarWidgetColor: Colors.white, backgroundColor: Colors.black,
          activeControlsWidgetColor: HomaGramTheme.turquoise,
          initAspectRatio: CropAspectRatioPreset.original, lockAspectRatio: aspectRatio != null,
          aspectRatioPresets: aspectRatio == null
              ? [CropAspectRatioPreset.original, CropAspectRatioPreset.square,
                  CropAspectRatioPreset.ratio3x2, CropAspectRatioPreset.ratio4x3, CropAspectRatioPreset.ratio16x9]
              : [CropAspectRatioPreset.original],
        ),
        IOSUiSettings(
          title: _t.createSelectCoverFrame, doneButtonTitle: _t.createConfirm, cancelButtonTitle: _t.createCancel,
          aspectRatioLockEnabled: aspectRatio != null,
          resetAspectRatioEnabled: aspectRatio == null,
          aspectRatioPresets: aspectRatio == null
              ? [CropAspectRatioPreset.original, CropAspectRatioPreset.square,
                  CropAspectRatioPreset.ratio3x2, CropAspectRatioPreset.ratio4x3, CropAspectRatioPreset.ratio16x9]
              : [CropAspectRatioPreset.original],
        ),
      ],
    );
    return cropped == null ? null : XFile(cropped.path, mimeType: 'image/jpeg');
  }

  Future<XFile?> _trimVideo(XFile file) async {
    final path = await Navigator.of(context).push<String>(MaterialPageRoute<String>(
      builder: (_) => VideoTrimScreen(file: File(file.path)),
    ));
    return path == null ? null : XFile(path, mimeType: 'video/mp4');
  }

  Future<void> _acceptMedia(XFile file, String type) async {
    final name = file.name.toLowerCase(), mime = file.mimeType ?? '';
    final allowed = type == 'video'
        ? mime == 'video/mp4' || mime == 'video/quicktime' || name.endsWith('.mp4') || name.endsWith('.mov')
        : mime == 'image/jpeg' || mime == 'image/png' || mime == 'image/webp' ||
            RegExp(r'\.(jpe?g|png|webp)$').hasMatch(name);
    if (!allowed) { _notice(_t.createUnsupportedFormat, error: true); return; }
    final size = await file.length();
    if (size > (type == 'video' ? 50 : 15) * 1024 * 1024) {
      _notice(type == 'video' ? _t.createVideoSizeLimit : _t.createImageSizeLimit, error: true);
      return;
    }
    Uint8List? cover;
    double? videoAspectRatio;
    if (type == 'video') {
      final controller = VideoPlayerController.file(File(file.path));
      try {
        await controller.initialize();
        videoAspectRatio = controller.value.aspectRatio;
        if (!videoAspectRatio.isFinite || videoAspectRatio <= 0) {
          throw StateError('Invalid video dimensions');
        }
      } finally {
        await controller.dispose();
      }
      cover = await VideoThumbnail.thumbnailData(
        video: file.path, imageFormat: ImageFormat.JPEG, maxWidth: 900, quality: 88, timeMs: 1000,
      );
      if (cover == null) { _notice(_t.createVideoPreviewFailed, error: true); return; }
    }
    if (mounted) setState(() {
      _media = file;
      _mediaType = type;
      _coverBytes = cover;
      _videoAspectRatio = videoAspectRatio;
    });
  }

  Future<void> _editSelectedMedia() async {
    final current = _media, type = _mediaType;
    if (current == null || type == null || _editing || _posting) return;
    setState(() => _editing = true);
    try {
      final edited = type == 'image' ? await _cropImage(current) : await _trimVideo(current);
      if (edited != null && mounted) await _acceptMedia(edited, type);
    } catch (error) { _notice(_t.createMediaEditFailed(error.toString()), error: true); }
    finally { if (mounted) setState(() => _editing = false); }
  }

  Future<void> _chooseCoverFromGallery() async {
    if (!_isReel || _editing || _posting) return;
    setState(() => _editing = true);
    try {
      final picked = await _picker.pickImage(source: ImageSource.gallery, maxWidth: 1800, maxHeight: 2400, imageQuality: 94);
      if (picked == null) return;
      final ratio = _videoAspectRatio;
      if (ratio == null || !ratio.isFinite || ratio <= 0) {
        _notice(_t.createVideoPreviewFailed, error: true);
        return;
      }
      final cropped = await _cropImage(picked, aspectRatio: ratio);
      if (cropped == null) return;
      final bytes = await cropped.readAsBytes();
      if (bytes.length > 15 * 1024 * 1024) { _notice(_t.createCoverLimit, error: true); return; }
      if (mounted) setState(() => _coverBytes = bytes);
    } catch (error) { _notice(_t.createCoverSelectFailed(error.toString()), error: true); }
    finally { if (mounted) setState(() => _editing = false); }
  }

  Future<void> _chooseVideoFrame() async {
    final media = _media;
    if (media == null || !_isReel || _editing || _posting) return;
    setState(() => _editing = true);
    VideoPlayerController? controller;
    try {
      controller = VideoPlayerController.file(File(media.path));
      await controller.initialize();
      final previewAspectRatio = _videoAspectRatio ?? controller.value.aspectRatio;
      final durationMs = controller.value.duration.inMilliseconds;
      if (durationMs <= 0 || !mounted) return;
      int selectedMs = (durationMs ~/ 10).clamp(0, durationMs), requestId = 0;
      Uint8List? preview;
      int? previewMs;
      bool isRendering = false;
      String? renderError;
      preview = await VideoThumbnail.thumbnailData(
        video: media.path,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 900,
        quality: 90,
        timeMs: selectedMs,
      );
      if (preview != null) previewMs = selectedMs;

      Future<void> render(int ms, StateSetter update) async {
        final token = ++requestId;
        update(() {
          isRendering = true;
          renderError = null;
        });
        try {
          final bytes = await VideoThumbnail.thumbnailData(
            video: media.path,
            imageFormat: ImageFormat.JPEG,
            maxWidth: 900,
            quality: 90,
            timeMs: ms,
          );
          if (token == requestId) {
            update(() {
              if (bytes != null) {
                preview = bytes;
                previewMs = ms;
              } else {
                renderError = _t.createExtractFrameFailed;
              }
              isRendering = false;
            });
          }
        } catch (_) {
          if (token == requestId) {
            update(() {
              renderError = _t.createFramePreviewFailed;
              isRendering = false;
            });
          }
        }
      }
      final selected = await showModalBottomSheet<Uint8List>(
        context: context, isScrollControlled: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
        builder: (sheetContext) => StatefulBuilder(builder: (context, update) {
          return SafeArea(child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 42, height: 4, decoration: BoxDecoration(
                color: Theme.of(context).dividerColor, borderRadius: BorderRadius.circular(9))),
              const SizedBox(height: 18),
              Text(_t.createSelectCoverFrame, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              const SizedBox(height: 14),
              ClipRRect(borderRadius: BorderRadius.circular(18), child: AspectRatio(
                aspectRatio: previewAspectRatio,
                child: preview == null || previewMs != selectedMs
                    ? const ColoredBox(
                        color: Colors.black12,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : Image.memory(preview!, fit: BoxFit.cover))),
              const SizedBox(height: 8),
              Text(
                isRendering ? _t.createFrameExtracting : _t.createVideoTime((selectedMs / 1000).toStringAsFixed(2)),
                style: Theme.of(context).textTheme.labelSmall,
              ),
              if (renderError != null) ...[
                const SizedBox(height: 5),
                Text(renderError!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 11)),
              ],
              const SizedBox(height: 8),
              Row(children: [
                const Icon(Icons.movie_outlined, size: 18),
                Expanded(child: Slider(
                  value: selectedMs.toDouble(), min: 0, max: durationMs.toDouble(),
                  onChanged: (value) {
                    selectedMs = value.round();
                    update(() { isRendering = true; renderError = null; });
                    render(selectedMs, update);
                  },
                )),
                Text('${(selectedMs / 1000).toStringAsFixed(1)} ${_t.storySecondsUnit}', style: const TextStyle(fontSize: 11)),
              ]),
              SizedBox(width: double.infinity, child: HomaGramSpringPress(child: FilledButton(
                onPressed: preview == null || previewMs != selectedMs || isRendering
                    ? null : () => Navigator.pop(sheetContext, preview),
                child: Text(_t.createSelectThisFrame)))),
            ]),
          ));
        }),
      );
      requestId++;
      if (selected != null && mounted) setState(() => _coverBytes = selected);
    } catch (error) { _notice(_t.createFrameExtractFailed(error.toString()), error: true); }
    finally {
      await controller?.dispose();
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _publish() async {
    final caption = _caption.text.trim();
    if (widget.initialReel && !_isReel) {
      _notice(_t.createChooseVideoFirst, error: true);
      return;
    }
    if (_isReel && _coverBytes == null) { _notice(_t.createReelCoverRequired, error: true); return; }
    if (caption.isEmpty && _media == null) { _notice(_t.createContentRequired, error: true); return; }
    if (caption.length > 2200) { _notice(_t.createCaptionLimit, error: true); return; }
    setState(() { _posting = true; _uploadProgress = 0; });
    String? uploadedPath, uploadedCoverPath;
    try {
      final client = AuthService.client, user = AuthService.client.auth.currentUser;
      if (user == null) throw StateError(_t.createSessionInvalid);
      final profile = await client.from('profiles').select('username,display_name').eq('id', user.id).maybeSingle();
      final metadata = user.userMetadata ?? const <String, dynamic>{};
      final emailPrefix = user.email?.split('@').first;
      final username = (profile?['username'] as String?)?.trim().isNotEmpty == true
          ? (profile!['username'] as String).trim()
          : (metadata['username'] as String?)?.trim().isNotEmpty == true
              ? (metadata['username'] as String).trim()
              : (emailPrefix?.trim().isNotEmpty == true ? emailPrefix!.trim() : 'user_${user.id.substring(0, 8)}');
      final displayName = (profile?['display_name'] as String?)?.trim().isNotEmpty == true
          ? (profile!['display_name'] as String).trim()
          : (metadata['full_name'] as String?)?.trim().isNotEmpty == true
              ? (metadata['full_name'] as String).trim()
              : username;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      if (_media != null) {
        final mime = _media!.mimeType ?? _mimeFromName(_media!.name, _mediaType!);
        final ext = _media!.name.contains('.') ? _media!.name.split('.').last.toLowerCase() : (_isReel ? 'mp4' : 'jpg');
        uploadedPath = '${user.id}/$stamp.$ext';
        if (_isReel) {
          const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
          const publishableKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
          final accessToken = client.auth.currentSession?.accessToken;
          if (supabaseUrl.isEmpty || publishableKey.isEmpty || accessToken == null) {
            throw StateError(_t.createSessionInvalid);
          }
          await SupabaseResumableUpload.upload(
            file: File(_media!.path),
            bucket: 'post-media',
            objectPath: uploadedPath,
            contentType: mime,
            projectUrl: supabaseUrl,
            publishableKey: publishableKey,
            accessToken: accessToken,
            onProgress: (progress) {
              if (mounted) setState(() => _uploadProgress = progress);
            },
          );
        } else {
          await client.storage.from('post-media').upload(uploadedPath, File(_media!.path),
            fileOptions: FileOptions(contentType: mime, upsert: false));
        }
      }
      if (_isReel && _coverBytes != null) {
        uploadedCoverPath = '${user.id}/${stamp}_cover.jpg';
        await client.storage.from('post-media').uploadBinary(uploadedCoverPath, _coverBytes!,
          fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: false));
      }
      await client.from('posts').insert({
        'author_id': user.id, 'author_username': username,
        'author_display_name': displayName, 'caption': caption,
        'media_path': uploadedPath, 'media_type': uploadedPath == null ? null : _mediaType,
        'is_reel': _isReel, 'cover_path': uploadedCoverPath,
      });
      if (mounted) Navigator.of(context).pop(true);
    } on StorageException catch (error) {
      await _removeUploaded(uploadedPath); await _removeUploaded(uploadedCoverPath);
      _notice(_t.createUploadFailed(error.message), error: true);
    } on PostgrestException catch (error) {
      await _removeUploaded(uploadedPath); await _removeUploaded(uploadedCoverPath);
      final detail = [error.message, if (error.code != null) _t.createErrorCode(error.code!),
        if (error.details != null) error.details.toString()].join(' • ');
      _notice(_t.createPublishFailed(detail), error: true);
    } catch (error) {
      await _removeUploaded(uploadedPath); await _removeUploaded(uploadedCoverPath);
      _notice(_t.createPublishFailed(error.toString()), error: true);
    } finally { if (mounted) setState(() => _posting = false); }
  }

  Future<void> _removeUploaded(String? path) async {
    if (path == null) return;
    try { await AuthService.client.storage.from('post-media').remove([path]); } catch (_) {}
  }

  String _mimeFromName(String name, String type) {
    final ext = name.split('.').last.toLowerCase();
    if (type == 'video') return ext == 'mov' ? 'video/quicktime' : 'video/mp4';
    if (ext == 'png') return 'image/png';
    if (ext == 'webp') return 'image/webp';
    return 'image/jpeg';
  }

  Widget _mediaPreview() {
    final isVideo = _isReel;
    return Container(
      decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(24), border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .2))),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AspectRatio(aspectRatio: isVideo ? (_videoAspectRatio ?? 9 / 16) : 4 / 5, child: Stack(fit: StackFit.expand, children: [
          if (isVideo && _coverBytes != null) Image.memory(_coverBytes!, fit: BoxFit.cover)
          else if (!isVideo) Image.file(File(_media!.path), fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.broken_image_outlined))),
          if (isVideo) const Center(child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 58)),
          Positioned(right: 12, top: 12, child: DecoratedBox(
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: .58), borderRadius: BorderRadius.circular(20)),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              child: Text(isVideo ? 'REEL' : 'POST', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w900))))),
        ])),
        Padding(padding: const EdgeInsets.fromLTRB(14, 12, 8, 10), child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(isVideo ? _t.createCoverReady : _t.createImageReady, style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 3),
            Text(_media!.name, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
          ])),
          HomaGramSpringPress(child: IconButton(onPressed: _posting || _editing ? null : _editSelectedMedia, icon: const Icon(Icons.tune_rounded))),
          HomaGramSpringPress(child: IconButton(onPressed: _posting || _editing ? null : () => setState(() {
            _media = null; _mediaType = null; _coverBytes = null; _videoAspectRatio = null;
          }), icon: const Icon(Icons.close_rounded))),
        ])),
        if (isVideo) Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), child: Row(children: [
          Expanded(child: HomaGramSpringPress(child: OutlinedButton.icon(onPressed: _posting || _editing ? null : _chooseVideoFrame,
            icon: const Icon(Icons.video_camera_back_outlined, size: 18), label: Text(_t.createChooseFrame)))),
          const SizedBox(width: 8),
          Expanded(child: HomaGramSpringPress(child: OutlinedButton.icon(onPressed: _posting || _editing ? null : _chooseCoverFromGallery,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18), label: Text(_t.createCoverFromGallery)))),
        ])),
      ]),
    );
  }

  Widget _pickerTile({required IconData icon, required String title, required String subtitle,
    required VoidCallback onTap, required Color accent}) => InkWell(
    onTap: _editing || _posting ? null : onTap, borderRadius: BorderRadius.circular(20),
    child: Container(padding: const EdgeInsets.all(16), decoration: BoxDecoration(
      color: Theme.of(context).cardTheme.color, borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .18))),
      child: Row(children: [
        Container(width: 48, height: 48, decoration: BoxDecoration(color: accent.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(15)), child: Icon(icon, color: accent, size: 25)),
        const SizedBox(width: 13),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 3), Text(subtitle, style: const TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
        ])),
        const Icon(Icons.arrow_forward_ios_rounded, size: 15, color: Color(0xFF8490A4)),
      ]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text((widget.initialReel || _isReel) ? _t.createReelTitle : _t.createPostTitle,
        style: const TextStyle(fontWeight: FontWeight.w900))),
      body: HomaGramEntrance(child: ListView(padding: const EdgeInsets.fromLTRB(18, 10, 18, 28), children: [
        Container(padding: const EdgeInsets.all(18), decoration: BoxDecoration(
          gradient: LinearGradient(colors: [HomaGramTheme.navy, HomaGramTheme.royalPurple.withValues(alpha: .94)],
            begin: Alignment.topRight, end: Alignment.bottomLeft), borderRadius: BorderRadius.circular(24)),
          child: Row(children: [
            const Icon(Icons.auto_awesome_rounded, color: Colors.white, size: 30), const SizedBox(width: 13),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_t.createPostHero,
                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text((widget.initialReel || _isReel) ? _t.createReelAuto : _t.createPostIntro,
                style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.6)),
            ])),
          ])),
        const SizedBox(height: 20),
        if (_media == null) ...[
          Text(_t.createChooseContent, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
          const SizedBox(height: 11),
          if (!widget.initialReel) ...[
            _pickerTile(icon: Icons.photo_library_outlined, title: _t.createPublishImage,
              subtitle: _t.createChooseImageHint,
              onTap: () => _chooseMedia(false), accent: HomaGramTheme.turquoise),
            const SizedBox(height: 10),
          ],
          _pickerTile(icon: Icons.movie_creation_outlined, title: _t.createBuildReel,
            subtitle: _t.createReelHint,
            onTap: () => _chooseMedia(true), accent: HomaGramTheme.royalPurple),
          if (!widget.initialReel) ...[
            const SizedBox(height: 10),
            Container(padding: const EdgeInsets.all(15), decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: .55), borderRadius: BorderRadius.circular(18)),
              child: Row(children: [ 
                Icon(Icons.text_fields_rounded, color: HomaGramTheme.turquoise), SizedBox(width: 10),
                Expanded(child: Text(_t.createTextPostHint,
                  style: TextStyle(fontSize: 11, height: 1.7))),
              ])),
          ],
        ] else _mediaPreview(),
        const SizedBox(height: 22),
        Text(_t.createCaption, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
        const SizedBox(height: 9),
        TextField(controller: _caption, maxLength: 2200, minLines: 4, maxLines: 8,
          onChanged: _searchMentions,
          textDirection: TextDirection.rtl,
          decoration: InputDecoration(hintText: _t.createCaptionHint,
            filled: true, fillColor: colors.surfaceContainerHighest.withValues(alpha: .42),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
            alignLabelWithHint: true)),
        _mentionSuggestionsPanel(),
        _selectedMentionPreview(),
        if (_editing) ...[
          const SizedBox(height: 12), const LinearProgressIndicator(), const SizedBox(height: 7),
          Text(_t.createPreparingMedia, textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: Color(0xFF8490A4))),
        ],
        const SizedBox(height: 10),
        Text(_t.createVideoReelNote,
          textAlign: TextAlign.center, style: TextStyle(fontSize: 11, height: 1.7, color: Color(0xFF8490A4))),
        if (_posting && _isReel) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(value: _uploadProgress, minHeight: 7),
          ),
          const SizedBox(height: 6),
          Text('${(_uploadProgress * 100).round()}%',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ],
        const SizedBox(height: 18),
        SizedBox(height: 54, child: HomaGramSpringPress(child: FilledButton.icon(
          onPressed: _posting || _editing ? null : _publish,
          icon: _posting ? const SizedBox(width: 18, height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.publish_rounded),
          label: Text(_posting ? _t.createPublishing : (widget.initialReel || _isReel) ? _t.createPublishReel : _t.createPublishPost,
            style: const TextStyle(fontWeight: FontWeight.w900)),
          style: FilledButton.styleFrom(backgroundColor: _isReel ? HomaGramTheme.royalPurple : HomaGramTheme.turquoise,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17))),
        ))),
      ])),
    );
  }
}
