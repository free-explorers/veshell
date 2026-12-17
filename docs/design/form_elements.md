# Form elements — style guide

Status: **applied across the shell.** Every field, search box, password
field and form button of the shell follows these rules. A new form starts
from the shared widgets below rather than its own decoration.

## Shared widgets

| Widget | Path | For |
| --- | --- | --- |
| `SearchField` | `src/shell/lib/shared/widget/form/search_field.dart` | Every search or filter box |
| `PasswordField` | `src/shell/lib/shared/widget/form/password_field.dart` | Every secret typed in: passwords, passphrases, Wi-Fi keys |
| `FormActions` | `src/shell/lib/shared/widget/form/form_actions.dart` | A form's buttons |

The theme (`_applyFormTheme` in `src/shell/lib/theme/provider/theme.dart`)
gives every other field its look, so a plain `TextField` with a plain
`InputDecoration` is already right.

## Text fields

- **Filled**, as Material 3 draws them: the theme sets `filled: true`. Do not
  add an `OutlineInputBorder` or a custom fill.
- **Standard height.** `isDense: true` only where the field sits in a row of
  compact controls: a toolbar, or inline beside a dropdown or a button of the
  same height (the file chooser's file name and filter).
- **Label or hint.** A field of a form has a `labelText`, which stays visible
  once something is typed. A `hintText` alone is for a field whose purpose is
  obvious from where it is: a search box, an address bar, a single field in a
  dialog that already says what to type.
- **Help and errors** go under the field: `helperText` for a rule
  (“At least 8 characters”), `errorText` for what went wrong. Both wrap to 3
  lines (the theme sets it); do not show errors in a snack bar when a field
  can carry them.
- **Inside a bar** (the browser's address bar, the terminal's find bar, a
  list header), the bar is already the surface: set `filled: false` and
  `border: InputBorder.none`, and say why in a comment.
- **Editing in place** keeps its own look and is the exception: renaming a
  file in its row (an outline around the name), a number stepper.
- **Spacing**: 12 between the fields of a form (`Column(spacing: 12)`), the
  buttons 8 apart. A form's fields fill the width of their card or dialog;
  a dialog's form is at most 400 wide.

## Search

`SearchField`, never a `TextField` of its own:

- a **rounded pill** with no border, a 2 px primary border while focused;
- a magnifier at its start, and a clear button at its end once something is
  typed (it empties the field, or calls `onClear` when the search clears its
  own way);
- **sizes**: `medium` (48, the default) in cards, lists and dialogs; `large`
  (56, `titleLarge` text) for the search that is a screen's main action, the
  overview's;
- its fill is **one step from its background**: `surfaceContainerHighest` by
  default; on a `surfaceContainerHighest` card, pass `fillColor` the surface
  instead.

## Passwords

`PasswordField`:

- hidden at first, an eye at its end to show it (“Show password” / “Hide
  password”), suggestions and autocorrect off; Tab goes past the eye, from
  the field to the next one (the eye is for the pointer);
- other actions on the secret (generate one) go in `actions`, before the
  eye;
- fields that show or hide together (a password and its confirmation) share
  one `isObscured` notifier.

## Lists of values

Values that each have a meaning of their own (the sites and applications of
a password entry) are a **list of items**, never a field taking one per
line: each row says what it is (an icon, a name rather than a code), and has
its button taking it out; one field under the list adds one more, offering
below it, as it is typed, what the text can be (a dropdown the arrows go
through), so that nothing is added unchecked (`VaultAddressEditor` in
`src/shell/lib/vault/widget/vault_address_list.dart`).

## Choices

- **Switch** for a setting that is on or off and applies at once.
- **FilterChip** for options that combine (a generated password's kinds of
  characters).
- **SegmentedButton** for a few exclusive choices seen together; a dropdown
  for longer or rarer lists. Dropdowns follow the theme (`DropdownMenu`
  preferred for new code).
- **Slider** for a range (a length, a volume), its value shown beside it.

## Buttons

- A form's buttons sit at its **end**: the other actions (Cancel, Back) as
  `TextButton`s, then the **main action last, a `FilledButton`**.
  `FormActions` lays them out and shows a spinner in the main action while
  it runs. A dialog's `actions` follow the same order.
- A **single action in a bar** or banner (“Stop sharing”):
  `FilledButton.tonal`.
- **Alternatives** beside a main action (choices of equal weight, such as the
  empty monitor's): `OutlinedButton`.
- **An action on a field** (open the vault, generate a password):
  an `IconButton`, `IconButton.filledTonal` when it is the field's own
  submit.
- No `ElevatedButton`: elevation is for surfaces, not buttons.
- A destructive main action asks first, in place (the entry's “Delete?”
  row), its confirm button a `FilledButton` in the error color.

## Exceptions

- The **lock screen** has its own look: it is drawn over the wallpaper, not
  over a surface of the shell.
- Fields **in bars** and **edited in place**, as above.
