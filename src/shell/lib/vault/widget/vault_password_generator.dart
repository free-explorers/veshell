import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';

/// How a password is generated: its length, and the kinds of characters
/// drawn, each among them.
@immutable
class PasswordRecipe {
  const PasswordRecipe({
    this.length = 20,
    this.lowerCase = true,
    this.upperCase = true,
    this.digits = true,
    this.symbols = true,
  });

  static const minLength = 8;
  static const maxLength = 64;

  final int length;
  final bool lowerCase;
  final bool upperCase;
  final bool digits;
  final bool symbols;

  /// The characters of each kind drawn; those that look alike (`l`, `I`,
  /// `O`, `0`, `1`) are left out.
  List<String> get kinds => [
    if (lowerCase) 'abcdefghijkmnopqrstuvwxyz',
    if (upperCase) 'ABCDEFGHJKLMNPQRSTUVWXYZ',
    if (digits) '23456789',
    if (symbols) '!#%&*+-=?@_',
  ];

  PasswordRecipe copyWith({
    int? length,
    bool? lowerCase,
    bool? upperCase,
    bool? digits,
    bool? symbols,
  }) => PasswordRecipe(
    length: length ?? this.length,
    lowerCase: lowerCase ?? this.lowerCase,
    upperCase: upperCase ?? this.upperCase,
    digits: digits ?? this.digits,
    symbols: symbols ?? this.symbols,
  );
}

/// A new password as [recipe] says, drawn by a secure random generator.
String generatePassword([PasswordRecipe recipe = const PasswordRecipe()]) {
  final kinds = recipe.kinds;
  if (kinds.isEmpty) {
    throw ArgumentError('No kind of character to draw');
  }
  final all = kinds.join();
  final random = Random.secure();
  while (true) {
    final password = String.fromCharCodes([
      for (var i = 0; i < recipe.length; i++)
        all.codeUnitAt(random.nextInt(all.length)),
    ]);
    final hasEach = kinds.every(
      (characters) => password.split('').any(characters.contains),
    );
    if (hasEach) {
      return password;
    }
  }
}

/// How passwords are generated, above the password field once one was: its
/// length, and the kinds of characters, one at least. Each change generates
/// another.
class PasswordRecipeRow extends StatelessWidget {
  const PasswordRecipeRow({
    required this.recipe,
    required this.onChanged,
    super.key,
  });

  final PasswordRecipe recipe;
  final ValueChanged<PasswordRecipe>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onChanged = this.onChanged;
    final kinds = recipe.kinds.length;

    Widget kind(
      String label,
      String tooltip, {
      required bool selected,
      required PasswordRecipe Function(bool selected) change,
    }) => Tooltip(
      message: tooltip,
      child: FilterChip(
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        // The last kind stays.
        onSelected: onChanged == null || (selected && kinds == 1)
            ? null
            : (selected) => onChanged(change(selected)),
      ),
    );

    return Row(
      spacing: 4,
      children: [
        Tooltip(
          message: l10n.vaultPasswordLength,
          child: SizedBox(
            width: 24,
            child: Text(
              '${recipe.length}',
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
        ),
        Expanded(
          child: Slider(
            value: recipe.length.toDouble(),
            min: PasswordRecipe.minLength.toDouble(),
            max: PasswordRecipe.maxLength.toDouble(),
            divisions: PasswordRecipe.maxLength - PasswordRecipe.minLength,
            label: '${recipe.length}',
            semanticFormatterCallback: (value) =>
                '${l10n.vaultPasswordLength} ${value.round()}',
            onChanged: onChanged == null
                ? null
                : (value) {
                    if (value.round() != recipe.length) {
                      onChanged(recipe.copyWith(length: value.round()));
                    }
                  },
          ),
        ),
        kind(
          'A-Z',
          l10n.vaultUpperCase,
          selected: recipe.upperCase,
          change: (selected) => recipe.copyWith(upperCase: selected),
        ),
        kind(
          'a-z',
          l10n.vaultLowerCase,
          selected: recipe.lowerCase,
          change: (selected) => recipe.copyWith(lowerCase: selected),
        ),
        kind(
          '0-9',
          l10n.vaultDigits,
          selected: recipe.digits,
          change: (selected) => recipe.copyWith(digits: selected),
        ),
        kind(
          '#?!',
          l10n.vaultSymbols,
          selected: recipe.symbols,
          change: (selected) => recipe.copyWith(symbols: selected),
        ),
      ],
    );
  }
}
