import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/file_chooser/model/file_chooser_request/file_chooser_request.serializable.dart';

part 'browser_ask.serializable.freezed.dart';
part 'browser_ask.serializable.g.dart';

/// What a page asks the user (`Ask` in `src/embedder/browser/ipc.rs`).
@Freezed(unionKey: 'kind')
sealed class BrowserAsk with _$BrowserAsk {
  const factory BrowserAsk.alert({required String message}) = BrowserAlertAsk;

  const factory BrowserAsk.confirm({required String message}) =
      BrowserConfirmAsk;

  /// A text to type, [text] at first.
  const factory BrowserAsk.prompt({
    required String message,
    required String text,
  }) = BrowserPromptAsk;

  /// Leaving a page that says it has changes to lose.
  const factory BrowserAsk.leave() = BrowserLeaveAsk;

  const factory BrowserAsk.permission({required BrowserPermission permission}) =
      BrowserPermissionAsk;

  /// A user name and a password, for a server or a proxy.
  const factory BrowserAsk.auth({
    required String host,
    required String realm,
    required bool proxy,

    /// Those given before were refused.
    required bool retry,
    required String user,
  }) = BrowserAuthAsk;

  /// Files to send.
  const factory BrowserAsk.files({
    required bool multiple,
    FileChooserFilterMessage? filter,
  }) = BrowserFilesAsk;

  /// Where to save a file, as [name] in [folder] at first.
  const factory BrowserAsk.save({
    required String name,
    required String folder,
  }) = BrowserSaveAsk;

  /// An option of a list (`<select>`), drawn at this place of the page.
  const factory BrowserAsk.select({
    required double x,
    required double y,
    required double width,
    required double height,
    required List<BrowserSelectOption> options,
  }) = BrowserSelectAsk;

  /// An entry of the context menu, opened at this point of the page.
  const factory BrowserAsk.menu({
    required double x,
    required double y,
    required List<BrowserMenuEntry> entries,
  }) = BrowserMenuAsk;

  factory BrowserAsk.fromJson(Map<String, dynamic> json) =>
      _$BrowserAskFromJson(json);
}

/// What a site may ask to do.
enum BrowserPermission {
  notifications,
  geolocation,
  camera,
  microphone,
  cameraAndMicrophone,
  clipboard;

  /// The permissions an answer to this one settles.
  List<BrowserPermission> get parts => switch (this) {
    cameraAndMicrophone => const [camera, microphone],
    _ => [this],
  };
}

/// An option of a list.
@freezed
abstract class BrowserSelectOption with _$BrowserSelectOption {
  const factory BrowserSelectOption({
    required String label,
    required bool enabled,

    /// The name of the options that follow.
    required bool group,

    /// Under such a name.
    required bool child,
    required bool selected,
  }) = _BrowserSelectOption;

  factory BrowserSelectOption.fromJson(Map<String, dynamic> json) =>
      _$BrowserSelectOptionFromJson(json);
}

/// An entry of the context menu, named by what it does; a separator without
/// a name.
@freezed
abstract class BrowserMenuEntry with _$BrowserMenuEntry {
  const factory BrowserMenuEntry({
    required String action,
    required bool enabled,
  }) = _BrowserMenuEntry;

  factory BrowserMenuEntry.fromJson(Map<String, dynamic> json) =>
      _$BrowserMenuEntryFromJson(json);
}

/// The user's answer to a [BrowserAsk]; refused by default.
@freezed
abstract class BrowserAnswer with _$BrowserAnswer {
  const factory BrowserAnswer({
    @Default(false) bool accepted,

    /// What was typed, the user name, or the context menu's entry.
    @Default('') String text,
    @Default('') String password,

    /// The option chosen in a list.
    int? index,

    /// The paths of the files to send, or the one to save to.
    @Default(<String>[]) List<String> files,
  }) = _BrowserAnswer;

  factory BrowserAnswer.fromJson(Map<String, dynamic> json) =>
      _$BrowserAnswerFromJson(json);
}
