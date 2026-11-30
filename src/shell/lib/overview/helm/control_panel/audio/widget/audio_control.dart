import 'dart:math';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/audio/widget/device_slider.dart';
import 'package:shell/shared/pulseaudio/provider/default_sink.dart';
import 'package:shell/shared/pulseaudio/provider/default_source.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_audio.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_sink_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_list.dart';
import 'package:shell/shared/widget/expandable_container.dart';
import 'package:shell/shared/widget/expandable_row.dart';
import 'package:shell/shared/widget/shell_icon.dart';

/// The Volume card: the default output's and input's rows, each opening
/// alone as a card of its own on the devices to choose from
/// ([ExpandableRow]); the rest of the card stays where it is.
class AudioControl extends StatelessWidget {
  const AudioControl({super.key});

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                ShellIcon(
                  MdiIcons.tuneVertical,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    context.l10n.volume,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
          ),
          ExpandableRow(
            builder: (context, {required isExpanded}) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AudioOutputControl(
                  isExpanded: isExpanded,
                  onTap: ExpandableContainer.of(context).toggle,
                ),
                if (isExpanded) const AudioOutputList(),
              ],
            ),
          ),
          ExpandableRow(
            builder: (context, {required isExpanded}) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AudioInputControl(
                  isExpanded: isExpanded,
                  onTap: ExpandableContainer.of(context).toggle,
                ),
                if (isExpanded) const AudioInputList(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The outputs to choose the default from, under the opened output row.
class AudioOutputList extends HookConsumerWidget {
  const AudioOutputList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final defaultSink = ref.watch(defaultPulseSinkProvider);
    final sinkList = ref
        .watch(pulseSinkListProvider)
        .requireValue
        .where((sink) => sink.available)
        .toList();
    // Flexible: a direct child of the opened row's column. A shade lighter
    // than the opened card; a Material, so the rows' ink paints on it.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: ListView.builder(
          shrinkWrap: true,
          itemBuilder: (context, index) {
            final sink = sinkList[index];
            return ListTile(
              leading: sink == defaultSink
                  ? const ShellIcon(MdiIcons.check)
                  : null,
              title: Text(sink.description),
              onTap: () {
                ref
                    .read(pulseClientProvider.notifier)
                    .setDefaultSink(sink.name);
              },
            );
          },
          itemCount: sinkList.length,
        ),
      ),
    );
  }
}

/// The inputs to choose the default from, under the opened input row.
class AudioInputList extends HookConsumerWidget {
  const AudioInputList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final defaultSource = ref.watch(defaultPulseSourceProvider);
    final sourceList = ref
        .watch(pulseSourceListProvider)
        .requireValue
        .where((source) => source.available)
        .toList();
    // Flexible: a direct child of the opened row's column. A shade lighter
    // than the opened card; a Material, so the rows' ink paints on it.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: ListView.builder(
          shrinkWrap: true,
          itemBuilder: (context, index) {
            final source = sourceList[index];
            return ListTile(
              leading: source == defaultSource
                  ? const ShellIcon(MdiIcons.check)
                  : null,
              title: Text(source.description),
              onTap: () {
                ref
                    .read(pulseClientProvider.notifier)
                    .setDefaultSource(source.name);
              },
            );
          },
          itemCount: sourceList.length,
        ),
      ),
    );
  }
}

class AudioOutputControl extends HookConsumerWidget {
  const AudioOutputControl({
    required this.isExpanded,
    required this.onTap,
    super.key,
  });
  final bool isExpanded;
  final void Function() onTap;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final defaultSink = ref.watch(defaultPulseSinkProvider);

    return ListTile(
      leading: IconButton(
        onPressed: () {
          ref
              .read(pulseClientProvider.notifier)
              .setSinkMute(defaultSink!.name, !defaultSink.mute);
        },
        icon: ShellIcon(
          defaultSink?.mute ?? true ? MdiIcons.volumeOff : MdiIcons.volumeHigh,
        ),
      ),
      title: DeviceSlider(
        label: defaultSink?.description ?? '',
        value: defaultSink?.mute ?? true ? 0.0 : defaultSink?.volume ?? 0.0,
        onChanged: defaultSink == null
            ? null
            : (value) {
                if (defaultSink.mute) {
                  ref
                      .read(pulseClientProvider.notifier)
                      .setSinkMute(defaultSink.name, false);
                }
                ref
                    .read(pulseClientProvider.notifier)
                    .setSinkVolume(defaultSink.name, value);
              },
      ),
      trailing: IconButton.filledTonal(
        onPressed: onTap,
        icon: ShellIcon(isExpanded ? MdiIcons.chevronUp : MdiIcons.chevronDown),
        style: IconButton.styleFrom(padding: EdgeInsets.zero),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class AudioInputControl extends HookConsumerWidget {
  const AudioInputControl({
    required this.isExpanded,
    required this.onTap,
    super.key,
  });
  final bool isExpanded;
  final void Function() onTap;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final defaultSource = ref.watch(defaultPulseSourceProvider);

    return ListTile(
      leading: IconButton(
        onPressed: () {
          ref
              .read(pulseClientProvider.notifier)
              .setSourceMute(defaultSource!.name, !defaultSource.mute);
        },
        icon: ShellIcon(
          defaultSource?.mute ?? true
              ? MdiIcons.microphoneOff
              : MdiIcons.microphone,
        ),
      ),
      title: DeviceSlider(
        label: defaultSource?.description ?? '',
        value: defaultSource?.mute ?? true
            ? 0.0
            : min(defaultSource?.volume ?? 0.0, 1),
        onChanged: defaultSource == null
            ? null
            : (value) {
                if (defaultSource.mute) {
                  ref
                      .read(pulseClientProvider.notifier)
                      .setSourceMute(defaultSource.name, false);
                }
                ref
                    .read(pulseClientProvider.notifier)
                    .setSourceVolume(defaultSource.name, value);
              },
      ),
      trailing: IconButton.filledTonal(
        onPressed: onTap,
        icon: ShellIcon(isExpanded ? MdiIcons.chevronUp : MdiIcons.chevronDown),
        style: IconButton.styleFrom(padding: EdgeInsets.zero),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
