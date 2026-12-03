import 'dart:math';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pulseaudio/pulseaudio.dart';
import 'package:shell/l10n/l10n.dart';
import 'package:shell/overview/helm/control_panel/audio/widget/device_slider.dart';
import 'package:shell/shared/pulseaudio/model/audio_device_details.dart';
import 'package:shell/shared/pulseaudio/model/bluetooth_audio_mode.dart';
import 'package:shell/shared/pulseaudio/provider/default_sink.dart';
import 'package:shell/shared/pulseaudio/provider/default_source.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_audio.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_card_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_sink_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_list.dart';
import 'package:shell/shared/pulseaudio/provider/pulse_source_output_list.dart';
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
///
/// A Bluetooth headset says which mode it is in, and is followed by an entry
/// for each other mode it can play in: choosing one switches the headset to
/// it ([audioOutputEntries]).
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
    final cards = ref.watch(pulseCardListProvider).value ?? const [];
    final entries = audioOutputEntries(sinkList, cards);
    // Flexible: a direct child of the opened row's column. A shade lighter
    // than the opened card; a Material, so the rows' ink paints on it.
    return Flexible(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: ListView.builder(
          shrinkWrap: true,
          itemBuilder: (context, index) => switch (entries[index]) {
            SinkOutputEntry(:final sink, :final mode) => _AudioDeviceTile(
              selected: sink == defaultSink,
              title: sink.description,
              details: audioDeviceDetails(
                context.l10n,
                name: sink.name,
                properties: sink.properties,
                channels: sink.channels,
                sampleRate: sink.sampleRate,
                volume: sink.volume,
                mute: sink.mute,
                mode: mode,
                status: mode == BluetoothAudioMode.headset
                    ? _headsetHolders(
                        context,
                        ref,
                        cards.firstWhere((card) => card.index == sink.card),
                      )
                    : null,
              ),
              onTap: () {
                ref
                    .read(pulseClientProvider.notifier)
                    .setDefaultSink(sink.name);
              },
            ),
            ModeOutputEntry(:final card, :final profile, :final mode) =>
              _AudioDeviceTile(
                selected: false,
                title: card.description ?? card.name,
                details: audioDeviceDetails(
                  context.l10n,
                  name: card.name,
                  properties: {if (card.bus != null) 'device.bus': card.bus!},
                  mode: mode,
                  codec: bluetoothProfileCodec(profile),
                ),
                onTap: () => ref
                    .read(pulseClientProvider.notifier)
                    .setCardProfileAsOutput(card, profile),
              ),
          },
          itemCount: entries.length,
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
    // A headset in high quality mode switches to headset mode once its
    // microphone records: say so before it is chosen.
    final highQualityHeadsets = (ref.watch(pulseCardListProvider).value ?? [])
        .where((card) => card.activeMode == BluetoothAudioMode.highQuality)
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
            final switchesMode = highQualityHeadsets.any(
              (card) => card.owns(cardIndex: source.card, name: source.name),
            );
            return _AudioDeviceTile(
              selected: source == defaultSource,
              title: source.description,
              details: audioDeviceDetails(
                context.l10n,
                name: source.name,
                properties: source.properties,
                channels: source.channels,
                sampleRate: source.sampleRate,
                volume: source.volume,
                mute: source.mute,
                status: switchesMode
                    ? context.l10n.bluetoothMicrophoneSwitchesMode
                    : null,
              ),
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

/// The applications holding [card] in headset mode, as its detail line says
/// them; null when none records from its microphone.
String? _headsetHolders(
  BuildContext context,
  WidgetRef ref,
  PulseAudioCard card,
) {
  final applications = applicationsRecordingFrom(
    card,
    ref.watch(pulseSourceListProvider).value ?? const [],
    ref.watch(pulseSourceOutputListProvider).value?.toList() ?? const [],
  );
  return applications.isEmpty
      ? null
      : context.l10n.bluetoothMicrophoneUsedBy(applications.join(', '));
}

/// A device of the audio pickers: its name on one line, its details on the
/// next, and a check when it is the default. Every row has the check's room,
/// so the names line up.
class _AudioDeviceTile extends StatelessWidget {
  const _AudioDeviceTile({
    required this.selected,
    required this.title,
    required this.details,
    required this.onTap,
  });

  final bool selected;
  final String title;
  final String details;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: SizedBox.square(
        dimension: 24,
        child: selected ? const ShellIcon(MdiIcons.check) : null,
      ),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(details, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: onTap,
    );
  }
}
