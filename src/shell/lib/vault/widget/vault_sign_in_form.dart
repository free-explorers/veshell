import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/shell_icon.dart';
import 'package:shell/vault/model/vault.serializable.dart';
import 'package:shell/vault/model/vault_provider.dart';
import 'package:shell/vault/provider/vault_settings.dart';
import 'package:shell/vault/provider/vaults.dart';

/// The servers offered before a self-hosted one, by their web address.
const _cloudServers = {
  'https://vault.bitwarden.com': 'bitwarden.com',
  'https://vault.bitwarden.eu': 'bitwarden.eu',
};

/// What the form asks for.
sealed class _Stage {
  const _Stage();
}

/// The server, the e-mail address and the master password.
final class _Credentials extends _Stage {
  const _Credentials();
}

/// The second step's code, by one of [methods].
final class _SecondStep extends _Stage {
  const _SecondStep(this.methods);

  final List<VaultMethod> methods;
}

/// The code the server sent to verify this new device.
final class _NewDevice extends _Stage {
  const _NewDevice();
}

/// Signs in to [provider]'s account: its server, e-mail address and master
/// password, then the code of a second step or of a new device when the
/// server asks for one. The master password is given again at each step, and
/// forgotten with the form.
class VaultSignInForm extends HookConsumerWidget {
  const VaultSignInForm({
    required this.provider,
    this.onDone,
    this.onBack,
    super.key,
  });

  final String provider;

  /// Signed in.
  final VoidCallback? onDone;

  /// Goes back, if the form has somewhere to go back to.
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final name = vaultName(ref.watch(vaultProfileProvider(provider)));
    final server = useState(_cloudServers.keys.first);
    final address = useTextEditingController();
    final email = useTextEditingController();
    final password = useTextEditingController();
    final code = useTextEditingController();
    final passwordFocus = useFocusNode();
    final codeFocus = useFocusNode();
    final stage = useState<_Stage>(const _Credentials());
    final method = useState<VaultMethod?>(null);
    final emailSent = useState(false);
    final isObscured = useState(true);
    final isBusy = useState(false);
    final error = useState<VaultError?>(null);
    useListenable(Listenable.merge([address, email, password, code]));

    final selfHosted = !_cloudServers.containsKey(server.value);
    String serverAddress() {
      if (!selfHosted) {
        return server.value;
      }
      final typed = address.text.trim();
      return typed.contains('://') ? typed : 'https://$typed';
    }

    Future<void> send(VaultSignInStep? step) async {
      if (isBusy.value) {
        return;
      }
      isBusy.value = true;
      error.value = null;
      try {
        final answer = await ref
            .read(vaultsProvider.notifier)
            .signIn(
              provider,
              server: serverAddress(),
              email: email.text.trim(),
              password: password.text,
              step: step,
            );
        if (!context.mounted) {
          return;
        }
        switch (answer.next) {
          case VaultSignInNext.done:
            onDone?.call();
            return;
          case VaultSignInNext.secondStep:
            stage.value = _SecondStep(answer.methods);
            method.value = answer.methods.first;
            emailSent.value = false;
          case VaultSignInNext.emailSent:
            emailSent.value = true;
          case VaultSignInNext.newDeviceCode:
            stage.value = const _NewDevice();
        }
        code.clear();
        codeFocus.requestFocus();
      } on PlatformException catch (failure) {
        if (!context.mounted) {
          return;
        }
        error.value = VaultError.byCode(failure.code);
        if (stage.value is _Credentials) {
          password.clear();
          passwordFocus.requestFocus();
        } else {
          code.clear();
          codeFocus.requestFocus();
        }
      } finally {
        if (context.mounted) {
          isBusy.value = false;
        }
      }
    }

    final current = stage.value;
    final step = switch (current) {
      _Credentials() => null,
      _SecondStep() => VaultCode(method.value!, code.text.trim()),
      _NewDevice() => VaultNewDeviceCode(code.text.trim()),
    };
    final canSend = switch (current) {
      _Credentials() =>
        email.text.trim().isNotEmpty &&
            password.text.isNotEmpty &&
            (!selfHosted || address.text.trim().isNotEmpty),
      _ => code.text.trim().isNotEmpty,
    };
    Future<void> submit() async {
      if (canSend) {
        await send(step);
      }
    }

    final message = switch (error.value) {
      null => null,
      VaultError.wrongPassword => l10n.vaultWrongSignIn,
      VaultError.wrongCode => l10n.vaultWrongCode,
      VaultError.unsupported => l10n.vaultMethodUnsupported,
      VaultError.badRequest => l10n.vaultBadServer,
      VaultError.unavailable => l10n.vaultServerUnreachable,
      _ => l10n.vaultUnavailable(name),
    };

    InputDecoration decoration(String label, {String? errorText}) =>
        InputDecoration(
          isDense: true,
          border: const OutlineInputBorder(),
          labelText: label,
          errorText: errorText,
          errorMaxLines: 3,
        );

    final content = switch (current) {
      _Credentials() => [
        DropdownButtonFormField<String>(
          mouseCursor: WidgetStateMouseCursor.clickable,
          dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
          initialValue: server.value,
          isExpanded: true,
          decoration: decoration(l10n.vaultServer),
          items: [
            for (final MapEntry(key: url, value: label)
                in _cloudServers.entries)
              DropdownMenuItem(value: url, child: Text(label)),
            DropdownMenuItem(
              value: '',
              child: Text(l10n.vaultServerSelfHosted),
            ),
          ],
          onChanged: isBusy.value
              ? null
              : (selected) => server.value = selected ?? server.value,
        ),
        if (selfHosted) ...[
          const SizedBox(height: 12),
          TextField(
            controller: address,
            autofocus: true,
            keyboardType: TextInputType.url,
            autocorrect: false,
            readOnly: isBusy.value,
            decoration: decoration(l10n.vaultServerAddress),
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          controller: email,
          autofocus: !selfHosted,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          readOnly: isBusy.value,
          decoration: decoration(l10n.vaultEmail),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: password,
          focusNode: passwordFocus,
          obscureText: isObscured.value,
          enableSuggestions: false,
          autocorrect: false,
          readOnly: isBusy.value,
          onSubmitted: (_) => submit(),
          decoration: decoration(l10n.vaultMasterPassword, errorText: message)
              .copyWith(
                suffixIcon: IconButton(
                  tooltip: isObscured.value
                      ? l10n.showPassword
                      : l10n.hidePassword,
                  icon: ShellIcon(
                    isObscured.value ? MdiIcons.eye : MdiIcons.eyeOff,
                  ),
                  onPressed: () => isObscured.value = !isObscured.value,
                ),
              ),
        ),
      ],
      _SecondStep(:final methods) => [
        Text(
          l10n.vaultSecondStep,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        if (methods.length > 1) ...[
          const SizedBox(height: 8),
          SegmentedButton<VaultMethod>(
            showSelectedIcon: false,
            segments: [
              for (final choice in methods)
                ButtonSegment(
                  value: choice,
                  label: Text(switch (choice) {
                    VaultMethod.authenticator => l10n.vaultMethodAuthenticator,
                    VaultMethod.email => l10n.vaultMethodEmail,
                    VaultMethod.yubiKey => 'YubiKey',
                  }),
                ),
            ],
            selected: {method.value!},
            onSelectionChanged: isBusy.value
                ? null
                : (selected) {
                    method.value = selected.single;
                    error.value = null;
                    code.clear();
                    codeFocus.requestFocus();
                  },
          ),
        ],
        const SizedBox(height: 12),
        Text(switch (method.value!) {
          VaultMethod.authenticator => l10n.vaultCodeAuthenticator,
          VaultMethod.email => l10n.vaultCodeEmail,
          VaultMethod.yubiKey => l10n.vaultCodeYubiKey,
        }),
        if (method.value == VaultMethod.email) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: isBusy.value || emailSent.value
                  ? null
                  : () => send(const VaultSendEmail()),
              child: Text(l10n.vaultSendCode),
            ),
          ),
        ],
        const SizedBox(height: 12),
        _CodeField(
          controller: code,
          focusNode: codeFocus,
          isBusy: isBusy.value,
          onSubmitted: submit,
          decoration: decoration(l10n.vaultCode, errorText: message),
        ),
      ],
      _NewDevice() => [
        Text(l10n.vaultNewDeviceCode),
        const SizedBox(height: 12),
        _CodeField(
          controller: code,
          focusNode: codeFocus,
          isBusy: isBusy.value,
          onSubmitted: submit,
          decoration: decoration(l10n.vaultCode, errorText: message),
        ),
      ],
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ...content,
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            spacing: 8,
            children: [
              if (onBack case final onBack?)
                TextButton(
                  onPressed: isBusy.value ? null : onBack,
                  child: Text(l10n.back),
                ),
              FilledButton(
                onPressed: isBusy.value || !canSend ? null : submit,
                child: isBusy.value
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        current is _Credentials ? l10n.vaultSignIn : l10n.next,
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A verification code: an authenticator's, an e-mail's, or the one a YubiKey
/// types.
class _CodeField extends StatelessWidget {
  const _CodeField({
    required this.controller,
    required this.focusNode,
    required this.isBusy,
    required this.onSubmitted,
    required this.decoration,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool isBusy;
  final VoidCallback onSubmitted;
  final InputDecoration decoration;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focusNode,
    autofocus: true,
    autocorrect: false,
    enableSuggestions: false,
    readOnly: isBusy,
    onSubmitted: (_) => onSubmitted(),
    decoration: decoration,
  );
}
