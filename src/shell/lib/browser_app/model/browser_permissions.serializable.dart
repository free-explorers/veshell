import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:shell/browser_app/model/browser_ask.serializable.dart';

part 'browser_permissions.serializable.freezed.dart';
part 'browser_permissions.serializable.g.dart';

/// What the user answered, for good, to the sites that asked to do something:
/// by origin (`https://example.org`), then by permission.
@freezed
abstract class BrowserSitePermissions with _$BrowserSitePermissions {
  const factory BrowserSitePermissions({
    @Default(<String, Map<String, bool>>{})
    Map<String, Map<String, bool>> sites,
  }) = _BrowserSitePermissions;
  const BrowserSitePermissions._();

  factory BrowserSitePermissions.fromJson(Map<String, dynamic> json) =>
      _$BrowserSitePermissionsFromJson(json);

  /// Whether [origin] may do [permission]; null when the user has to say. One
  /// part refused refuses the whole.
  bool? answerFor(String origin, BrowserPermission permission) {
    final answers = [
      for (final part in permission.parts) sites[origin]?[part.name],
    ];
    if (answers.contains(false)) {
      return false;
    }
    return answers.contains(null) ? null : true;
  }

  BrowserSitePermissions withAnswer(
    String origin,
    BrowserPermission permission, {
    required bool allowed,
  }) => copyWith(
    sites: {
      ...sites,
      origin: {
        ...?sites[origin],
        for (final part in permission.parts) part.name: allowed,
      },
    },
  );

  BrowserSitePermissions without(String origin) => copyWith(
    sites: {
      for (final MapEntry(:key, :value) in sites.entries)
        if (key != origin) key: value,
    },
  );
}
