import 'dart:ui' show TextRange;

import 'package:shell/launcher/model/launcher_item.dart';

/// Where a word starts: what a search matches, and what is emphasized.
final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);

final _spaces = RegExp(r'\s+');

/// An item as the search reads it, case aside: once, for every search typed.
class SearchedLauncherItem {
  SearchedLauncherItem(this.item);

  final LauncherItem item;

  late final String _name = item.name.toLowerCase();
  late final String _address = item.address.toLowerCase();
  late final String _bareAddress = _bare(_address);

  /// What only an application is also found by.
  late final List<String> _keywords = switch (item) {
    LauncherApplication(:final keywords) => [
      for (final keyword in keywords) keyword.toLowerCase(),
    ],
    _ => const [],
  };
}

/// The [items] matching [query], best first, [limit] at most.
///
/// Case is ignored. Those whose name or address starts with the search come
/// first, then those with a word that starts with each of its words, then the
/// applications found by their keywords too; within each, by [scoreOf], the
/// highest first, then by name.
List<LauncherItem> searchLauncherItems(
  Iterable<SearchedLauncherItem> items,
  String query, {
  required double Function(LauncherItem item) scoreOf,
  int limit = 7,
}) {
  final words = _queryWords(query);
  if (words.isEmpty) {
    return const [];
  }
  // An address is as well typed with its scheme and `www.` as without.
  final whole = words.join(' ');
  final bareWhole = _bare(whole);
  final matches =
      [
        for (final searched in items)
          if (_tierOf(searched, whole, bareWhole, words) case final tier?)
            (item: searched.item, tier: tier, score: scoreOf(searched.item)),
      ]..sort((a, b) {
        final byTier = a.tier.compareTo(b.tier);
        if (byTier != 0) {
          return byTier;
        }
        final byScore = b.score.compareTo(a.score);
        return byScore != 0
            ? byScore
            : compareLauncherNames(a.item.name, b.item.name);
      });
  return [for (final match in matches.take(limit)) match.item];
}

/// The alphabetical order of the launcher, case ignored.
int compareLauncherNames(String a, String b) =>
    a.toLowerCase().compareTo(b.toLowerCase());

/// The parts of [text] that [query] matches: at the start of each word, the
/// longest word of the search.
List<TextRange> matchedLauncherRanges(String text, String query) {
  final words = _queryWords(query);
  if (words.isEmpty) {
    return const [];
  }
  final lower = text.toLowerCase();
  // A letter whose lower case is longer shifts what follows: say nothing
  // rather than emphasize the wrong letters.
  if (lower.length != text.length) {
    return const [];
  }
  final ranges = <TextRange>[];
  for (final word in _word.allMatches(lower)) {
    if (ranges.isNotEmpty && word.start < ranges.last.end) {
      continue;
    }
    var length = 0;
    for (final queryWord in words) {
      if (queryWord.length > length &&
          lower.startsWith(queryWord, word.start)) {
        length = queryWord.length;
      }
    }
    if (length > 0) {
      ranges.add(TextRange(start: word.start, end: word.start + length));
    }
  }
  return ranges;
}

List<String> _queryWords(String query) => query
    .toLowerCase()
    .split(_spaces)
    .where((word) => word.isNotEmpty)
    .toList();

/// How well [searched] matches the search, [whole] ([bareWhole] for an address)
/// and by its [words]: 0 is best; null when it does not.
int? _tierOf(
  SearchedLauncherItem searched,
  String whole,
  String bareWhole,
  List<String> words,
) {
  final SearchedLauncherItem(
    _name: name,
    _address: address,
    _keywords: keywords,
  ) = searched;
  if (name.startsWith(whole) ||
      address.isNotEmpty && searched._bareAddress.startsWith(bareWhole)) {
    return 0;
  }
  bool isIn(String word) =>
      _startsWord(name, word) || _startsWord(address, word);
  if (words.every(isIn)) {
    return 1;
  }
  return keywords.isNotEmpty &&
          words.every(
            (word) =>
                isIn(word) ||
                keywords.any((keyword) => _startsWord(keyword, word)),
          )
      ? 2
      : null;
}

/// [address] without its scheme and `www.`.
String _bare(String address) => address.replaceFirst(_prefix, '');

final _prefix = RegExp(r'^(https?://)?(www\.)?');

/// Whether [word] is at the start of a word of [text].
bool _startsWord(String text, String word) {
  for (
    var index = text.indexOf(word);
    index >= 0;
    index = text.indexOf(word, index + 1)
  ) {
    if (index == 0 || !_isInWord(text, index - 1)) {
      return true;
    }
  }
  return false;
}

bool _isInWord(String text, int index) => _word.hasMatch(text[index]);
