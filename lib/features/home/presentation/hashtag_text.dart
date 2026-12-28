import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Renders hashtags as interactive inline text without changing the stored caption.
class HashtagText extends StatefulWidget {
  const HashtagText({
    required this.text,
    required this.onTap,
    this.style,
    this.maxLines,
    this.overflow = TextOverflow.clip,
    this.textDirection,
  });

  final String text;
  final ValueChanged<String> onTap;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow overflow;
  final TextDirection? textDirection;

  @override
  State<HashtagText> createState() => _HashtagTextState();
}

class _HashtagTextState extends State<HashtagText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void didUpdateWidget(covariant HashtagText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      for (final recognizer in _recognizers) {
        recognizer.dispose();
      }
      _recognizers.clear();
    }
  }

  @override
  void dispose() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spans = <TextSpan>[];
    final pattern = RegExp(r'(?<![\p{L}\p{N}_])#[\p{L}\p{N}_]{2,}', unicode: true);
    var cursor = 0;
    var recognizerIndex = 0;
    for (final match in pattern.allMatches(widget.text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: widget.text.substring(cursor, match.start)));
      }
      final tag = match.group(0)!;
      final recognizer = recognizerIndex < _recognizers.length
          ? _recognizers[recognizerIndex]
          : TapGestureRecognizer();
      if (recognizerIndex == _recognizers.length) _recognizers.add(recognizer);
      recognizerIndex++;
      recognizer.onTap = () => widget.onTap(tag);
      spans.add(TextSpan(
        text: tag,
        style: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w800,
        ),
        recognizer: recognizer,
      ));
      cursor = match.end;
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
