import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:record/record.dart';

import '../../../app/theme/app_theme.dart';

typedef VoiceSendCallback = Future<void> Function(
  Uint8List bytes,
  Duration duration,
);

class VoiceRecorderButton extends StatefulWidget {
  const VoiceRecorderButton({
    required this.onSend,
    this.enabled = true,
    this.onRecordingChanged,
    super.key,
  });

  final VoiceSendCallback onSend;
  final bool enabled;
  final ValueChanged<bool>? onRecordingChanged;

  @override
  State<VoiceRecorderButton> createState() => _VoiceRecorderButtonState();
}

class _VoiceRecorderButtonState extends State<VoiceRecorderButton> {
  final AudioRecorder _recorder = AudioRecorder();
  Timer? _clock;
  StreamSubscription<Amplitude>? _amplitudeSubscription;
  DateTime? _startedAt;
  Offset? _pointerOrigin;
  bool _pointerHeld = false;
  bool _pointerCancelled = false;
  Duration _duration = Duration.zero;
  List<double> _amplitudeHistory = List<double>.filled(24, .08);
  bool _recording = false;
  bool _locked = false;
  bool _cancelled = false;
  bool _sending = false;
  String? _recordingPath;

  Future<void> _begin(PointerDownEvent event) async {
    if (!widget.enabled || _recording || _sending) return;
    _pointerOrigin = event.position;
    _pointerHeld = true;
    _pointerCancelled = false;
    try {
      if (!await _recorder.hasPermission()) {
        if (mounted) _showMessage('برای ضبط پیام صوتی، اجازهٔ میکروفون لازم است.');
        return;
      }
      final path = '${Directory.systemTemp.path}/homagram_voice_${DateTime.now().microsecondsSinceEpoch}.m4a';
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 96000,
          sampleRate: 44100,
          numChannels: 1,
          autoGain: true,
          echoCancel: true,
          noiseSuppress: true,
        ),
        path: path,
      );
      if (!mounted) {
        await _recorder.stop();
        return;
      }
      setState(() {
        _recording = true;
        _locked = false;
        _cancelled = false;
        _duration = Duration.zero;
        _amplitudeHistory = List<double>.filled(24, .08);
        _recordingPath = path;
        _startedAt = DateTime.now();
      });
      widget.onRecordingChanged?.call(true);
      HapticFeedback.mediumImpact();
      _clock = Timer.periodic(const Duration(milliseconds: 100), (_) {
        final start = _startedAt;
        if (mounted && start != null) {
          final elapsed = DateTime.now().difference(start);
          setState(() => _duration = elapsed > const Duration(minutes: 5)
              ? const Duration(minutes: 5) : elapsed);
          if (elapsed >= const Duration(minutes: 5)) unawaited(_finishAndSend());
        }
      });
      _amplitudeSubscription = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 90))
          .listen((value) {
        if (mounted) {
          final sample = ((value.current + 60) / 60).clamp(0, 1).toDouble();
          setState(() {
            _amplitudeHistory = [..._amplitudeHistory.skip(1), sample];
          });
        }
      });
      if (!_pointerHeld) {
        if (_pointerCancelled) {
          unawaited(_discard());
        } else {
          unawaited(_finishAndSend());
        }
      }
    } catch (error) {
      if (mounted) _showMessage('شروع ضبط صدا ناموفق بود. دوباره تلاش کنید.');
    }
  }

  void _move(PointerMoveEvent event) {
    if (!_recording || _locked || _pointerOrigin == null) return;
    final delta = event.position - _pointerOrigin!;
    // Accept horizontal cancellation in either direction. The composer is
    // mirrored in RTL layouts, so a single signed direction is unreliable.
    if (delta.dx.abs() > 82) {
      _cancelled = true;
      _pointerHeld = false;
      unawaited(_discard());
    } else if (delta.dy < -62) {
      setState(() => _locked = true);
      HapticFeedback.selectionClick();
    }
  }

  Future<void> _pointerUp(PointerEvent event) async {
    _pointerHeld = false;
    // A release event can arrive immediately after the cancel drag. Never
    // interpret that release as a send once cancellation has been requested.
    if (_cancelled) return;
    if (!_recording || _locked) return;
    await _finishAndSend();
  }

  Future<void> _finishAndSend() async {
    if (!_recording || _sending) return;
    setState(() => _sending = true);
    final duration = _duration;
    File? recordedFile;
    try {
      final path = await _recorder.stop();
      await _stopObservers();
      if (path == null || duration < const Duration(milliseconds: 500)) {
        final file = path == null ? null : File(path);
        if (file != null && await file.exists()) await file.delete();
        if (mounted) _showMessage('پیام صوتی خیلی کوتاه است.');
        return;
      }
      final file = File(path);
      recordedFile = file;
      if (!await file.exists()) throw StateError('Recorded audio file not found');
      final bytes = await file.readAsBytes();
      await widget.onSend(bytes, duration);
    } catch (error) {
      if (mounted) _showMessage('ارسال پیام صوتی انجام نشد. دوباره تلاش کنید.');
    } finally {
      if (recordedFile != null) {
        try {
          if (await recordedFile.exists()) await recordedFile.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _recording = false;
          _locked = false;
          _sending = false;
          _recordingPath = null;
          _pointerOrigin = null;
          _pointerHeld = false;
        });
        widget.onRecordingChanged?.call(false);
      }
    }
  }

  Future<void> _discard() async {
    _pointerHeld = false;
    if (!_recording) return;
    try {
      final path = await _recorder.stop();
      await _stopObservers();
      final target = path ?? _recordingPath;
      if (target != null) {
        final file = File(target);
        if (await file.exists()) await file.delete();
      }
    } catch (_) {}
    if (mounted) {
      setState(() {
        _recording = false;
        _locked = false;
        _sending = false;
        _recordingPath = null;
        _pointerOrigin = null;
        _pointerHeld = false;
      });
      widget.onRecordingChanged?.call(false);
      if (_cancelled) HapticFeedback.heavyImpact();
    }
  }

  Future<void> _stopObservers() async {
    _clock?.cancel();
    _clock = null;
    await _amplitudeSubscription?.cancel();
    _amplitudeSubscription = null;
  }

  void _showMessage(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _format(Duration value) =>
      '${value.inMinutes.toString().padLeft(2, '0')}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

  Future<void> _disposeRecorder() async {
    try {
      if (_recording) await _recorder.cancel();
    } catch (_) {}
    final path = _recordingPath;
    if (path != null) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    try { await _recorder.dispose(); } catch (_) {}
  }

  @override
  void dispose() {
    _clock?.cancel();
    final subscription = _amplitudeSubscription;
    if (subscription != null) unawaited(subscription.cancel());
    unawaited(_disposeRecorder());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (_sending) {
      return Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(28),
        ),
        child: const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 10),
            Text('در حال ارسال پیام صوتی…', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
          ],
        ),
      );
    }
    if (_recording && _locked) {
      return Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .5)),
        ),
        child: Row(children: [
          IconButton(
            tooltip: 'لغو ضبط',
            onPressed: _discard,
            icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
          ),
          const Icon(Icons.mic_rounded, color: HomaGramTheme.turquoise, size: 20),
          const SizedBox(width: 8),
          Text(_format(_duration), style: const TextStyle(fontFeatures: [])),
          const SizedBox(width: 8),
          Expanded(child: _LiveWave(samples: _amplitudeHistory)),
          const SizedBox(width: 8),
          Text('ضبط قفل شده', style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant)),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'ارسال پیام صوتی',
            onPressed: _sending ? null : _finishAndSend,
            icon: _sending
                ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.send_rounded, size: 19),
          ),
        ]),
      );
    }
    if (_recording) {
      return Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(28),
        ),
        child: Row(children: [
          const Icon(Icons.fiber_manual_record_rounded, color: Colors.redAccent, size: 12),
          const SizedBox(width: 8),
          Text(_format(_duration), style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(width: 12),
          Expanded(child: _LiveWave(samples: _amplitudeHistory)),
          const SizedBox(width: 8),
          const Icon(Icons.swipe_up_rounded, size: 17),
          const SizedBox(width: 4),
          const Text('قفل', style: TextStyle(fontSize: 11)),
          const SizedBox(width: 10),
          const Icon(Icons.chevron_left_rounded, size: 17),
          const Text('لغو', style: TextStyle(fontSize: 11)),
        ]),
      );
    }
    return Listener(
      onPointerDown: _begin,
      onPointerMove: _move,
      onPointerUp: _pointerUp,
      onPointerCancel: (_) {
        _pointerCancelled = true;
        _pointerHeld = false;
        _discard();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          gradient: widget.enabled
              ? const LinearGradient(colors: [Color(0xFF20C6C7), Color(0xFF2878A8)])
              : null,
          color: widget.enabled ? null : colors.surfaceContainerHighest,
          shape: BoxShape.circle,
          boxShadow: widget.enabled
              ? [BoxShadow(color: HomaGramTheme.turquoise.withValues(alpha: .25), blurRadius: 13, offset: const Offset(0, 4))]
              : const [],
        ),
        child: Icon(Icons.mic_rounded, color: widget.enabled ? Colors.white : colors.onSurfaceVariant),
      ),
    );
  }
}

class _LiveWave extends StatelessWidget {
  const _LiveWave({required this.samples});
  final List<double> samples;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 32,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: List.generate(24, (index) {
        final sample = index < samples.length ? samples[index] : .08;
        final height = 4 + sample * 26;
        return Container(
          width: 3,
          height: height.clamp(4, 30).toDouble(),
          decoration: BoxDecoration(
            color: HomaGramTheme.turquoise.withValues(alpha: .42 + sample * .55),
            borderRadius: BorderRadius.circular(4),
          ),
        );
      }),
    ),
  );
}

class VoiceMessagePlayer extends StatefulWidget {
  const VoiceMessagePlayer({
    required this.url,
    this.durationMs,
    this.compact = false,
    super.key,
  });
  final String url;
  final int? durationMs;
  final bool compact;

  @override
  State<VoiceMessagePlayer> createState() => _VoiceMessagePlayerState();
}

class _VoiceMessagePlayerState extends State<VoiceMessagePlayer> {
  late final AudioPlayer _player;
  bool _loading = true;
  String? _error;
  double _speed = 1;

  @override
  void initState() {
    super.initState();
    _player = AudioPlayer();
    _load();
  }

  Future<void> _load() async {
    try {
      await _player.setUrl(widget.url);
      if (mounted) setState(() => _loading = false);
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = 'صدا در دسترس نیست'; });
    }
  }

  String _time(Duration value) =>
      '${value.inMinutes.toString().padLeft(2, '0')}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  void dispose() {
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final total = _player.duration ?? Duration(milliseconds: widget.durationMs ?? 0);
    return Container(
      width: widget.compact ? double.infinity : 250,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: .58),
        borderRadius: BorderRadius.circular(17),
        border: Border.all(color: HomaGramTheme.turquoise.withValues(alpha: .2)),
      ),
      child: Row(children: [
        StreamBuilder<PlayerState>(
          stream: _player.playerStateStream,
          builder: (context, snapshot) {
            final playing = snapshot.data?.playing ?? false;
            return IconButton.filled(
              visualDensity: VisualDensity.compact,
              onPressed: _loading || _error != null
                  ? null
                  : () async {
                      if (playing) {
                        await _player.pause();
                      } else {
                        if (_player.processingState == ProcessingState.completed) await _player.seek(Duration.zero);
                        await _player.play();
                      }
                    },
              icon: _loading
                  ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
            );
          },
        ),
        const SizedBox(width: 7),
        Expanded(child: Column(mainAxisSize: MainAxisSize.min, children: [
          StreamBuilder<Duration>(
            stream: _player.positionStream,
            builder: (context, snapshot) {
              final position = snapshot.data ?? Duration.zero;
              final maxMs = math.max(1, total.inMilliseconds);
              return Column(children: [
                SizedBox(
                  height: 27,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: List.generate(26, (index) {
                      final progress = (index + 1) / 26;
                      final active = position.inMilliseconds / maxMs >= progress;
                      final h = 7 + ((index * 17) % 17);
                      return GestureDetector(
                        onTap: () => _player.seek(Duration(milliseconds: (maxMs * progress).round())),
                        child: Container(
                          width: 3,
                          height: h.toDouble(),
                          decoration: BoxDecoration(
                            color: active ? HomaGramTheme.turquoise : colors.onSurfaceVariant.withValues(alpha: .42),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text(_error ?? _time(position), style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant)),
                  Text(_time(total), style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant)),
                ]),
              ]);
            },
          ),
        ])),
        const SizedBox(width: 5),
        PopupMenuButton<double>(
          tooltip: 'سرعت پخش',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 42, minHeight: 36),
          onSelected: (value) {
            setState(() => _speed = value);
            _player.setSpeed(value);
          },
          itemBuilder: (_) => [0.75, 1.0, 1.25, 1.5, 2.0]
              .map((value) => PopupMenuItem(value: value, child: Text('${value}×'))).toList(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Text('${_speed}×', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
          ),
        ),
      ]),
    );
  }
}
