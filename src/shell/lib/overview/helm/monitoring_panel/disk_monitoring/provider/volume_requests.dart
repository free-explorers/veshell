import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/model/volume_request.dart';
import 'package:shell/overview/helm/monitoring_panel/disk_monitoring/provider/udisks.dart';

part 'volume_requests.g.dart';

/// The requests made of the volumes, by their id: the one going on, or the
/// last one when it failed.
@riverpod
class VolumeRequests extends _$VolumeRequests {
  @override
  IMap<String, VolumeRequest> build() => const IMapConst({});

  /// Does what [volume] offers.
  Future<void> run(Volume volume) async {
    final id = volume.id;
    final block = volume.block;
    if (block == null || (state[id]?.isBusy ?? false)) return;
    final service = ref.read(udisksServiceProvider);
    state = state.add(id, const VolumeRequest());
    VolumeFailure? failure;
    try {
      switch (volume.action) {
        case VolumeAction.mount:
          await service.mount(block);
        case VolumeAction.unmount:
          await service.unmount(block);
        case VolumeAction.eject:
          await service.eject(volume.drive!);
        case null:
          break;
      }
    } on Object catch (error) {
      failure = volumeFailure(error);
    }
    if (!ref.mounted) return;
    state = failure == null
        ? state.remove(id)
        : state.add(id, VolumeRequest(failure: failure));
  }
}
