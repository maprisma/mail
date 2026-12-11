import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_mail_core/maprisma_mail_core.dart';

import 'app_look.dart';
import 'theme.dart' show monoFont;

/// Draws the backend's safe document tree (omamail's sanitizer output: elements, attributes
/// and text only — no HTML, no scripts, no styles reach the app) in the window's own type:
/// paragraphs, headings, lists, quotes, preformatted text, simple tables, links and, once
/// allowed, pictures as data: URIs. Remote addresses are never fetched here.
class DocumentView extends StatelessWidget {
  const DocumentView({super.key, required this.root, required this.onLink, this.onLinkTap, this.scale = 1});
  final DocNode root;
  final void Function(String url) onLink;
  final void Function(String url, String anchorText)? onLinkTap;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final blocks = _Builder(context, onLink, onLinkTap, scale).blocks(root.children);
    return SelectionArea(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: blocks),
    );
  }
}

const _blockTags = {
  'p', 'div', 'section', 'article', 'header', 'footer', 'main', 'aside', 'nav', 'center', 'address', 'figure', 'figcaption',
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'li', 'blockquote', 'pre', 'table', 'thead', 'tbody', 'tfoot', 'tr',
  'hr', 'dl', 'dt', 'dd', 'body', 'html', 'form', 'fieldset', 'details', 'summary',
};

final class _Builder {
  _Builder(this.context, this.onLink, this.onLinkTap, this.scale)
      : theme = Theme.of(context),
        base = Theme.of(context).textTheme.bodyMedium!.copyWith(height: 1.45);
  final BuildContext context;
  final void Function(String) onLink;
  final void Function(String, String)? onLinkTap;
  final double scale;
  final ThemeData theme;
  final TextStyle base;

  TextStyle get body => base.copyWith(fontSize: (base.fontSize ?? 14) * scale);

  bool _isBlock(DocNode n) => !n.isText && _blockTags.contains(n.name);

  List<Widget> blocks(List<DocNode> nodes, {int depth = 0}) {
    final out = <Widget>[];
    var inline = <DocNode>[];
    void flush() {
      if (inline.isEmpty) return;
      final spans = _inline(inline, body);
      inline = [];
      if (_blank(spans)) return;
      out.add(_paragraph(TextSpan(children: spans)));
    }

    for (final n in nodes) {
      if (_isBlock(n)) {
        flush();
        final w = block(n, depth: depth);
        if (w != null) out.add(w);
      } else {
        inline.add(n);
      }
    }
    flush();
    return out;
  }

  bool _blank(List<InlineSpan> spans) => spans.every((s) => s is TextSpan && (s.toPlainText().trim().isEmpty) && (s.children?.every((c) => c is TextSpan && c.toPlainText().trim().isEmpty) ?? true));

  Widget _paragraph(InlineSpan span, {TextStyle? style}) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.sm),
        child: Text.rich(span, style: style ?? body),
      );

  Widget? block(DocNode n, {int depth = 0}) {
    final colors = theme.colorScheme;
    switch (n.name) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final style = switch (n.name) {
          'h1' => theme.textTheme.titleLarge,
          'h2' => theme.textTheme.titleMedium,
          _ => theme.textTheme.titleSmall,
        }!
            .copyWith(fontSize: ((switch (n.name) { 'h1' => theme.textTheme.titleLarge, 'h2' => theme.textTheme.titleMedium, _ => theme.textTheme.titleSmall }!.fontSize) ?? 16) * scale);
        return Padding(
          padding: const EdgeInsets.only(top: AppSpace.sm, bottom: AppSpace.sm),
          child: Text.rich(TextSpan(children: _inline(n.children, style)), style: style),
        );
      case 'hr':
        return const Padding(padding: EdgeInsets.symmetric(vertical: AppSpace.sm), child: Divider(height: 1));
      case 'ul' || 'ol':
        final items = n.children.where((c) => !c.isText || c.text.trim().isNotEmpty).toList();
        var number = 0;
        return Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in items)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 24, child: Text(n.name == 'ol' ? '${++number}.' : '•', style: body, textAlign: TextAlign.end)),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: blocks(item.name == 'li' ? item.children : [item], depth: depth + 1))),
                  ],
                ),
            ],
          ),
        );
      case 'blockquote':
        return Container(
          margin: const EdgeInsets.only(bottom: AppSpace.sm),
          padding: const EdgeInsets.only(left: AppSpace.md),
          decoration: BoxDecoration(border: Border(left: BorderSide(color: colors.outlineVariant, width: 3))),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: colors.onSurfaceVariant),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: blocks(n.children, depth: depth + 1)),
          ),
        );
      case 'pre':
        return Container(
          margin: const EdgeInsets.only(bottom: AppSpace.sm),
          padding: const EdgeInsets.all(AppSpace.sm),
          color: colors.surfaceContainer,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(_text(n), style: body.copyWith(fontFamily: monoFont(context))),
          ),
        );
      case 'table' || 'thead' || 'tbody' || 'tfoot':
        final rows = <DocNode>[];
        void collect(DocNode t) {
          for (final c in t.children) {
            if (c.name == 'tr') {
              rows.add(c);
            } else if (const {'thead', 'tbody', 'tfoot'}.contains(c.name)) {
              collect(c);
            }
          }
        }

        collect(n);
        if (rows.isEmpty) return null;
        return Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final r in rows)
                Builder(builder: (_) {
                  final cells = r.children.where((c) => c.name == 'td' || c.name == 'th').toList();
                  if (cells.isEmpty) return const SizedBox.shrink();
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final c in cells)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
                            child: DefaultTextStyle.merge(
                              style: c.name == 'th' ? const TextStyle(fontWeight: FontWeight.w600) : null,
                              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: blocks(c.children, depth: depth + 1)),
                            ),
                          ),
                        ),
                    ],
                  );
                }),
            ],
          ),
        );
      case 'tr':
        return block(DocNode({'type': 'element', 'name': 'table', 'children': [n.raw]}), depth: depth);
      default:
        final inner = blocks(n.children, depth: depth + 1);
        if (inner.isEmpty) return null;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: inner);
    }
  }

  String _text(DocNode n) => n.isText ? n.text : (n.name == 'br' ? '\n' : n.children.map(_text).join());

  List<InlineSpan> _inline(List<DocNode> nodes, TextStyle style, {String? link, String linkText = ''}) {
    final out = <InlineSpan>[];
    for (final n in nodes) {
      if (n.isText) {
        final text = n.text.replaceAll(RegExp(r'[ \t\r\n]+'), ' ');
        if (text.isEmpty) continue;
        if (link != null) {
          final anchor = linkText.isEmpty ? text.trim() : linkText;
          out.add(TextSpan(
            text: text,
            style: style.copyWith(color: theme.colorScheme.primary, decoration: TextDecoration.underline, decorationColor: theme.colorScheme.primary),
            recognizer: TapGestureRecognizer()..onTap = () => onLinkTap != null ? onLinkTap!(link, anchor) : onLink(link),
            mouseCursor: SystemMouseCursors.click,
          ));
        } else {
          out.add(TextSpan(text: text, style: style));
        }
        continue;
      }
      switch (n.name) {
        case 'br':
          out.add(const TextSpan(text: '\n'));
        case 'b' || 'strong':
          out.addAll(_inline(n.children, style.copyWith(fontWeight: FontWeight.w700), link: link, linkText: linkText));
        case 'i' || 'em' || 'cite':
          out.addAll(_inline(n.children, style.copyWith(fontStyle: FontStyle.italic), link: link, linkText: linkText));
        case 'u' || 'ins':
          out.addAll(_inline(n.children, style.copyWith(decoration: TextDecoration.underline), link: link, linkText: linkText));
        case 's' || 'del' || 'strike':
          out.addAll(_inline(n.children, style.copyWith(decoration: TextDecoration.lineThrough), link: link, linkText: linkText));
        case 'code' || 'kbd' || 'tt' || 'samp':
          out.addAll(_inline(n.children, style.copyWith(fontFamily: monoFont(context)), link: link, linkText: linkText));
        case 'small' || 'sub' || 'sup':
          out.addAll(_inline(n.children, style.copyWith(fontSize: (style.fontSize ?? 14) * .85), link: link, linkText: linkText));
        case 'a':
          final href = n.attr('href');
          final safe = RegExp(r'^(https?:|mailto:)', caseSensitive: false).hasMatch(href) ? href : null;
          final anchor = _text(n).replaceAll(RegExp(r'[ \t\r\n]+'), ' ').trim();
          out.addAll(_inline(n.children, style, link: safe ?? link, linkText: safe != null ? anchor : linkText));
        case 'img':
          final image = _image(n);
          if (image != null) out.add(WidgetSpan(child: image, alignment: PlaceholderAlignment.middle));
        default:
          if (_isBlock(n)) {
            // A block inside inline content: its text on its own line.
            out.add(const TextSpan(text: '\n'));
            out.addAll(_inline(n.children, style, link: link, linkText: linkText));
            out.add(const TextSpan(text: '\n'));
          } else {
            out.addAll(_inline(n.children, style, link: link, linkText: linkText));
          }
      }
    }
    return out;
  }

  /// Only pictures the backend handed over as raster data (approved and fetched by it).
  Widget? _image(DocNode n) {
    final src = n.attr('src');
    final match = RegExp(r'^data:image/(png|jpeg|gif|webp|bmp);base64,(.*)$', dotAll: true).firstMatch(src);
    if (match == null) return null;
    try {
      final bytes = base64.decode(base64.normalize(match.group(2)!.replaceAll(RegExp(r'\s'), '')));
      final alt = n.attr('alt');
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 640),
        child: Image.memory(bytes, fit: BoxFit.contain, semanticLabel: alt.isEmpty ? null : alt, errorBuilder: (_, _, _) => Text(alt)),
      );
    } on FormatException {
      return null;
    }
  }
}
