import 'package:flutter_test/flutter_test.dart';
import 'package:shell/native_app/native_applications.dart';
import 'package:shell/terminal_app/model/terminal_state.serializable.dart';

void main() {
  group('NativeStateConverter', () {
    const converter = NativeStateConverter();

    test("reads a state back with its application's key", () {
      const state = TerminalNativeState(cwd: '/home/user/src');
      final json = converter.toJson(state)! as Map;

      expect(json['runtimeType'], 'terminal');
      expect(converter.fromJson(json), state);
    });
  });
}
