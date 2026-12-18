import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/settings/provider/state/terminal_font_setting.dart';

part 'terminal_font.g.dart';

/// Monospace families tried when fontconfig names none.
const terminalFontFallback = [
  'Noto Sans Mono',
  'DejaVu Sans Mono',
  'Liberation Mono',
  'Hack',
  'Source Code Pro',
  'Ubuntu Mono',
];

/// The terminal's font: a family, then the families that draw the characters
/// it lacks (symbols, icon fonts, other scripts, emoji).
///
/// With [coverage], the characters each family has, a glyph is laid out with
/// the one family that draws it ([fallbackFor]) rather than the whole list:
/// the text engine's cost grows with the list, and fontconfig's is long (a
/// family per script).
@immutable
class TerminalFont {
  TerminalFont({
    required this.family,
    required this.fallback,
    this.coverage = const {},
  });

  /// The font of [families], fontconfig's families for `monospace`, best
  /// first; without any, the fixed monospace list.
  factory TerminalFont.fromSortedFamilies(
    Iterable<String> families, {
    Map<String, FontCoverage> coverage = const {},
  }) {
    final unique = <String>{
      for (final family in families)
        if (family.trim().isNotEmpty) family.trim(),
    }.toList();
    if (unique.isEmpty) {
      return TerminalFont(
        family: terminalFontFallback.first,
        fallback: terminalFontFallback.sublist(1),
      );
    }
    return TerminalFont(
      family: unique.first,
      fallback: unique.sublist(1),
      coverage: coverage,
    );
  }

  final String family;
  final List<String> fallback;

  /// The characters of each family, when fontconfig listed them.
  final Map<String, FontCoverage> coverage;

  final _choices = <int, List<String>>{};

  /// The fallback families to lay [text] out with: none when [family] draws
  /// it, else the first fallback that does; the whole list when that is not
  /// known, and for a color glyph (an emoji sequence picks its font as a
  /// whole).
  List<String> fallbackFor(String text, {bool color = false}) {
    if (coverage.isEmpty || text.isEmpty || color) {
      return fallback;
    }
    final rune = text.runes.first;
    return _choices[rune] ??= _choose(rune);
  }

  List<String> _choose(int rune) {
    if (coverage[family]?.contains(rune) ?? false) {
      return const [];
    }
    for (final candidate in fallback) {
      if (coverage[candidate]?.contains(rune) ?? false) {
        return [candidate];
      }
    }
    return fallback;
  }

  @override
  bool operator ==(Object other) =>
      other is TerminalFont &&
      other.family == family &&
      listEquals(other.fallback, fallback);

  @override
  int get hashCode => Object.hash(family, Object.hashAll(fallback));
}

/// The characters a font family has: sorted, disjoint ranges.
class FontCoverage {
  FontCoverage(this._ranges);

  /// The coverage of fontconfig's `charset` strings ([charsets], one per font
  /// of the family): hexadecimal code points and ranges, `20-7e a0`.
  factory FontCoverage.parse(Iterable<String> charsets) {
    final ranges = <(int, int)>[];
    for (final charset in charsets) {
      for (final token in charset.split(' ')) {
        if (token.isEmpty) {
          continue;
        }
        final dash = token.indexOf('-');
        final start = int.tryParse(
          dash < 0 ? token : token.substring(0, dash),
          radix: 16,
        );
        final end = dash < 0
            ? start
            : int.tryParse(token.substring(dash + 1), radix: 16);
        if (start != null && end != null) {
          ranges.add((start, end));
        }
      }
    }
    ranges.sort((a, b) => a.$1.compareTo(b.$1));
    final merged = <int>[];
    for (final (start, end) in ranges) {
      if (merged.isNotEmpty && start <= merged.last + 1) {
        if (end > merged.last) {
          merged.last = end;
        }
      } else {
        merged
          ..add(start)
          ..add(end);
      }
    }
    return FontCoverage(Int32List.fromList(merged));
  }

  /// Start and end (inclusive) of each range, in order.
  final Int32List _ranges;

  bool contains(int rune) {
    var low = 0;
    var high = _ranges.length ~/ 2 - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      if (rune < _ranges[2 * middle]) {
        high = middle - 1;
      } else if (rune > _ranges[2 * middle + 1]) {
        low = middle + 1;
      } else {
        return true;
      }
    }
    return false;
  }
}

/// The coverage of each of [families] in `fc-list`'s [output], lines of
/// `family<TAB>charset`.
Map<String, FontCoverage> parseFontCoverage(
  String output,
  Set<String> families,
) {
  final charsets = <String, List<String>>{};
  for (final line in output.split('\n')) {
    final tab = line.indexOf('\t');
    if (tab <= 0) {
      continue;
    }
    final family = line.substring(0, tab);
    if (families.contains(family)) {
      (charsets[family] ??= []).add(line.substring(tab + 1));
    }
  }
  return {
    for (final MapEntry(:key, :value) in charsets.entries)
      key: FontCoverage.parse(value),
  };
}

/// The terminal's font and its fallbacks, in the order fontconfig sorts them
/// for the family of the settings (`monospace` when none is set): the shell's
/// text engine matches family names only, it neither resolves fontconfig's
/// generic aliases nor asks fontconfig for a family that has a missing
/// character (a prompt's icons, emoji, CJK).
@Riverpod(keepAlive: true)
Future<TerminalFont> terminalFont(Ref ref) async {
  final family = ref.watch(terminalFontFamilySettingProvider);
  try {
    final (sorted, listed) = await (
      Process.run('fc-match', [
        '--sort',
        r'--format=%{family[0]}\n',
        '--',
        fontconfigPattern(family),
      ]),
      ref.read(fontCharsetListingProvider.future),
    ).wait;
    if (sorted.exitCode == 0) {
      final families = (sorted.stdout as String).split('\n');
      final wanted = families.toSet();
      var coverage = parseFontCoverage(listed, wanted);
      if (!coverage.containsKey(families.first)) {
        // A font installed since the listing: list again, once.
        ref.invalidate(fontCharsetListingProvider);
        coverage = parseFontCoverage(
          await ref.read(fontCharsetListingProvider.future),
          wanted,
        );
      }
      return TerminalFont.fromSortedFamilies(families, coverage: coverage);
    }
  } on Object {
    // No fontconfig tools: the fixed list decides.
  }
  return TerminalFont.fromSortedFamilies(const []);
}

/// The fontconfig pattern of the terminal's [family]: the family, its
/// characters that fontconfig's pattern syntax reads (a size after `-`,
/// properties after `:`, another family after `,`) escaped, then `monospace`,
/// so that a family no longer installed falls back to a monospace font rather
/// than to fontconfig's default sans serif.
String fontconfigPattern(String family) {
  if (family.isEmpty) {
    return 'monospace';
  }
  final escaped = family.replaceAllMapped(
    RegExp(r'[\\\-:,]'),
    (match) => '\\${match[0]}',
  );
  return '$escaped,monospace';
}

/// `fc-list`'s lines of `family<TAB>charset` for every installed font, empty
/// without fontconfig: listed once, and again only when the chosen family is
/// missing from it.
@Riverpod(keepAlive: true)
Future<String> fontCharsetListing(Ref ref) async {
  try {
    final listed = await Process.run('fc-list', [
      r'--format=%{family[0]}\t%{charset}\n',
    ]);
    if (listed.exitCode == 0) {
      return listed.stdout as String;
    }
  } on Object {
    // No fontconfig tools: no coverage.
  }
  return '';
}
