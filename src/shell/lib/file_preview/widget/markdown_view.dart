import 'dart:math' as math;

import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

/// Renders GitHub-flavoured Markdown with the shell's theme: headings,
/// paragraphs, emphasis, lists, quotes, code, tables and rules. Images show
/// their description, links their text; the content is selectable.
class MarkdownView extends StatelessWidget {
  const MarkdownView({required this.content, super.key});

  final String content;

  @override
  Widget build(BuildContext context) {
    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parse(content);
    final blocks = _Blocks(Theme.of(context));
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(24),
        itemCount: nodes.length,
        itemBuilder: (context, index) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: blocks.block(nodes[index]),
        ),
      ),
    );
  }
}

/// Builds the widgets of Markdown nodes for one theme.
class _Blocks {
  _Blocks(this.theme);

  final ThemeData theme;

  TextStyle get _body => theme.textTheme.bodyMedium!.copyWith(height: 1.5);

  TextStyle get _code => _body.copyWith(
    fontFamily: 'monospace',
    fontSize: (_body.fontSize ?? 14) * 0.92,
    backgroundColor: theme.colorScheme.surfaceContainerHighest,
  );

  Widget block(md.Node node) {
    if (node is md.Text) {
      return Text.rich(TextSpan(text: node.text, style: _body));
    }
    final element = node as md.Element;
    return switch (element.tag) {
      'h1' => _heading(element, theme.textTheme.headlineSmall),
      'h2' => _heading(element, theme.textTheme.titleLarge),
      'h3' => _heading(element, theme.textTheme.titleMedium),
      'h4' || 'h5' || 'h6' => _heading(element, theme.textTheme.titleSmall),
      'ul' || 'ol' => _list(element),
      'blockquote' => _quote(element),
      'pre' => _codeBlock(element),
      'hr' => const Divider(),
      'table' => _table(element),
      _ => Text.rich(
        TextSpan(children: inlines(element.children), style: _body),
      ),
    };
  }

  Widget _heading(md.Element element, TextStyle? style) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text.rich(
      TextSpan(children: inlines(element.children), style: style),
    ),
  );

  Widget _children(List<md.Node> nodes) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (index, node) in nodes.indexed)
        Padding(
          padding: EdgeInsets.only(top: index == 0 ? 0 : 8),
          child: block(node),
        ),
    ],
  );

  Widget _list(md.Element element) {
    final ordered = element.tag == 'ol';
    final start = int.tryParse(element.attributes['start'] ?? '') ?? 1;
    final items = element.children?.whereType<md.Element>().toList() ?? [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, item) in items.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 28,
                  child: Text(
                    ordered ? '${start + index}.' : '•',
                    style: _body,
                  ),
                ),
                Expanded(child: _listItem(item)),
              ],
            ),
          ),
      ],
    );
  }

  /// A list item holds inline content directly, or blocks (paragraphs,
  /// nested lists) when the list is loose.
  Widget _listItem(md.Element item) {
    final children = item.children ?? const <md.Node>[];
    final hasBlocks = children.any(
      (child) =>
          child is md.Element &&
          const {
            'p',
            'ul',
            'ol',
            'pre',
            'blockquote',
            'table',
          }.contains(child.tag),
    );
    if (!hasBlocks) {
      return Text.rich(TextSpan(children: inlines(children), style: _body));
    }
    // Inline runs between blocks are paragraphs of their own.
    final blocks = <md.Node>[];
    final run = <md.Node>[];
    void flush() {
      if (run.isNotEmpty) {
        blocks.add(md.Element('p', [...run]));
        run.clear();
      }
    }

    for (final child in children) {
      if (child is md.Element &&
          const {
            'p',
            'ul',
            'ol',
            'pre',
            'blockquote',
            'table',
          }.contains(child.tag)) {
        flush();
        blocks.add(child);
      } else {
        run.add(child);
      }
    }
    flush();
    return _children(blocks);
  }

  Widget _quote(md.Element element) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(
        left: BorderSide(color: theme.colorScheme.outlineVariant, width: 4),
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.only(left: 12),
      child: _children(element.children ?? const []),
    ),
  );

  Widget _codeBlock(md.Element element) => DecoratedBox(
    decoration: BoxDecoration(
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
    ),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.all(12),
      child: Text(
        element.textContent.trimRight(),
        style: _code.copyWith(backgroundColor: Colors.transparent),
      ),
    ),
  );

  Widget _table(md.Element element) {
    final rows = <(bool, md.Element)>[
      for (final section
          in element.children?.whereType<md.Element>() ?? <md.Element>[])
        for (final row
            in section.children?.whereType<md.Element>() ?? <md.Element>[])
          (section.tag == 'thead', row),
    ];
    final columns = rows.fold<int>(
      0,
      (count, row) => math.max(count, row.$2.children?.length ?? 0),
    );
    if (columns == 0) {
      return const SizedBox.shrink();
    }
    final border = BorderSide(color: theme.colorScheme.outlineVariant);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder.symmetric(inside: border, outside: border),
        children: [
          for (final (isHeader, row) in rows)
            TableRow(
              decoration: isHeader
                  ? BoxDecoration(color: theme.colorScheme.surfaceContainerHigh)
                  : null,
              children: [
                for (var column = 0; column < columns; column++)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Text.rich(
                      TextSpan(
                        children: switch (row.children) {
                          final cells? when column < cells.length =>
                            switch (cells[column]) {
                              final md.Element cell => inlines(cell.children),
                              final md.Node cell => [
                                TextSpan(text: cell.textContent),
                              ],
                            },
                          _ => const [],
                        },
                        style: isHeader
                            ? _body.copyWith(fontWeight: FontWeight.bold)
                            : _body,
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  /// The inline spans of [nodes].
  List<InlineSpan> inlines(List<md.Node>? nodes, [TextStyle? style]) => [
    for (final node in nodes ?? const <md.Node>[]) ..._inline(node, style),
  ];

  List<InlineSpan> _inline(md.Node node, TextStyle? style) {
    if (node is md.Text) {
      return [TextSpan(text: node.text, style: style)];
    }
    final element = node as md.Element;
    final base = style ?? const TextStyle();
    return switch (element.tag) {
      'strong' => inlines(
        element.children,
        base.copyWith(fontWeight: FontWeight.bold),
      ),
      'em' => inlines(
        element.children,
        base.copyWith(fontStyle: FontStyle.italic),
      ),
      'del' => inlines(
        element.children,
        base.copyWith(decoration: TextDecoration.lineThrough),
      ),
      'code' => [TextSpan(text: element.textContent, style: _code)],
      'a' => inlines(
        element.children,
        base.copyWith(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        ),
      ),
      'br' => [const TextSpan(text: '\n')],
      'img' => [
        TextSpan(
          text: element.attributes['alt'] ?? '',
          style: base.copyWith(
            fontStyle: FontStyle.italic,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
      'input' => [
        TextSpan(
          text: element.attributes['checked'] != null ? '☑ ' : '☐ ',
          style: style,
        ),
      ],
      _ => inlines(element.children, style),
    };
  }
}
