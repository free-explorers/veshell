import 'package:flutter/services.dart';

/// What the compositor's player of a file says while it plays.
class MediaPlayerState {
  const MediaPlayerState({
    required this.position,
    required this.duration,
    required this.isPlaying,
    required this.hasEnded,
    required this.width,
    required this.height,
    required this.error,
  });

  factory MediaPlayerState.fromJson(Map<String, dynamic> json) =>
      MediaPlayerState(
        position: _duration(json['positionMs']),
        duration: _duration(json['durationMs']),
        isPlaying: json['isPlaying'] as bool? ?? false,
        hasEnded: json['hasEnded'] as bool? ?? false,
        width: json['width'] as int?,
        height: json['height'] as int?,
        error: json['error'] as String?,
      );

  static Duration? _duration(Object? milliseconds) => switch (milliseconds) {
    final int value => Duration(milliseconds: value),
    _ => null,
  };

  final Duration? position;
  final Duration? duration;
  final bool isPlaying;
  final bool hasEnded;

  /// The size of the frames painted, once the first one is: none for audio.
  final int? width;
  final int? height;
  final String? error;
}

/// A file played by the compositor (`src/embedder/media_player.rs`): its
/// sound goes to the audio server, its video frames to [textureId].
class MediaPlayer {
  MediaPlayer._(this.playerId, this.textureId);

  static const _channel = MethodChannel('platform', JSONMethodCodec());

  /// Opens [path], paused on its first frame.
  static Future<MediaPlayer> open(String path) async {
    final opened = await _channel.invokeMapMethod<String, dynamic>(
      'media_player_open',
      {'path': path},
    );
    return MediaPlayer._(
      opened!['playerId'] as int,
      opened['textureId'] as int,
    );
  }

  final int playerId;
  final int textureId;
  var _closed = false;

  Future<void> _command(String command, [Map<String, Object?>? extra]) async {
    if (_closed) {
      return;
    }
    await _channel.invokeMethod<void>('media_player_command', {
      'playerId': playerId,
      'command': command,
      ...?extra,
    });
  }

  Future<void> play() => _command('play');

  Future<void> pause() => _command('pause');

  Future<void> seek(Duration position) =>
      _command('seek', {'positionMs': position.inMilliseconds});

  Future<void> setVolume(double volume) =>
      _command('volume', {'volume': volume});

  /// The player's state, or null once it is closed.
  Future<MediaPlayerState?> state() async {
    if (_closed) {
      return null;
    }
    final state = await _channel.invokeMapMethod<String, dynamic>(
      'media_player_state',
      {'playerId': playerId},
    );
    return state == null ? null : MediaPlayerState.fromJson(state);
  }

  /// Stops it and frees its texture.
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _channel.invokeMethod<void>('media_player_close', {
      'playerId': playerId,
    });
  }
}
