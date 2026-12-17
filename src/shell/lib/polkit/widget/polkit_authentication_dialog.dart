import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/shared/widget/form/password_field.dart';

class PolkitAuthenticationDialog extends HookConsumerWidget {
  const PolkitAuthenticationDialog(this.message, {super.key});
  final String message;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final password = useTextEditingController();
    useListenable(password);

    return Dialog(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 32),
              Text(
                context.l10n.authenticationRequired,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 32),
              Text(message),
              const SizedBox(height: 32),
              PasswordField(
                controller: password,
                autofocus: true,
                hintText: context.l10n.password,
                onSubmitted: (value) => Navigator.of(context).pop(value),
              ),
              const SizedBox(height: 32),
              Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                    },
                    child: Text(context.l10n.cancel),
                  ),
                  const SizedBox(width: 16),
                  FilledButton(
                    onPressed: password.text.isEmpty
                        ? null
                        : () {
                            Navigator.of(context).pop(password.text);
                          },
                    child: Text(context.l10n.authenticate),
                  ),
                ],
              ),
              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }
}
