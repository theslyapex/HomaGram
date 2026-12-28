import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Renders URLs and optional hashtags as tappable inline text.
class LinkifiedText extends StatefulWidget {
  const LinkifiedText({
    required this.text,
    this.onHashtagTap,
    this.style,
    this.maxLines,
    this.overflow = TextOverflow.clip,
    this.textDirection,
  });

  final String text;
  final ValueChanged<String>? onHashtagTap;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow overflow;
  final TextDirection? textDirection;

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void didUpdateWidget(covariant LinkifiedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.onHashtagTap != widget.onHashtagTap) {
      _disposeRecognizers();
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  Future<void> _openUrl(String value) async {
    final candidate = value.startsWith('www.') ? 'https://$value' : value;
    final uri = Uri.tryParse(candidate);
    if (uri == null ||
        !const ['http', 'https'].contains(uri.scheme.toLowerCase()) ||
        uri.host.isEmpty) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (error) {
      debugPrint('Could not open message URL: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pattern = RegExp(
      r'''(https?://[^\s<>()\[\]{}"،؛]+|www\.[^\s<>()\[\]{}"،؛]+|(?<![\p{L}\p{N}_])#[\p{L}\p{N}_]{2,})''',
      unicode: true,
      caseSensitive: false,
    );
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final match in pattern.allMatches(widget.text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: widget.text.substring(cursor, match.start)));
      }
      var token = match.group(0)!;
      final isUrl = token.startsWith('http://') ||
          token.startsWith('https://') || token.startsWith('www.');
      while (isUrl && token.isNotEmpty && '.,!?،؛:'.contains(token[token.length - 1])) {
        token = token.substring(0, token.length - 1);
      }
      if (token.isEmpty) continue;
      final recognizer = TapGestureRecognizer();
      _recognizers.add(recognizer);
      if (isUrl) {
        recognizer.onTap = () => _openUrl(token);
      } else if (widget.onHashtagTap != null) {
        recognizer.onTap = () => widget.onHashtagTap!(token);
      }
      spans.add(TextSpan(
        text: token,
        style: TextStyle(
          color: isUrl || widget.onHashtagTap != null
              ? Theme.of(context).colorScheme.primary
              : widget.style?.color,
          decoration: isUrl ? TextDecoration.underline : TextDecoration.none,
          fontWeight: isUrl ? FontWeight.w700 : FontWeight.w800,
        ),
        recognizer: recognizer,
      ));
      cursor = match.start + match.group(0)!.length;
    }
    if (cursor < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(cursor)));
    }

    return Text.rich(
      TextSpan(style: widget.style, children: spans),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      textDirection: widget.textDirection,
    );
  }
}
