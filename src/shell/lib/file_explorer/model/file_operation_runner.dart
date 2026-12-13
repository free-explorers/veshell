import 'dart:async';
import 'dart:isolate';

import 'package:shell/file_explorer/model/file_operations.dart';

/// A file operation under way.
abstract interface class FileOperationJob {
  /// How far it is, a few times a second.
  Stream<FileProgress> get progress;

  /// What it did, once it is over.
  Future<FileOperationResult> get result;

  /// Stops it at the next chunk; what is done so far stays, and is undoable.
  void cancel();
}

/// Starts file operations.
typedef FileOperationRunner =
    FileOperationJob Function(FileOperationRequest request);

/// Runs each operation on an isolate of its own: listing, copying and
/// trashing a tree never block the shell's frames.
FileOperationJob runFileOperationOnIsolate(
  FileOperationRequest request, {
  FileOperationEnvironment? environment,
}) => _IsolateJob(request, environment ?? FileOperationEnvironment.current());

/// Runs each operation in the calling isolate, for tests.
FileOperationJob runFileOperationInPlace(
  FileOperationRequest request, {
  required FileOperationEnvironment environment,
}) => _InPlaceJob(request, environment);

class _InPlaceJob implements FileOperationJob {
  _InPlaceJob(FileOperationRequest request, FileOperationEnvironment env) {
    result = performFileOperation(
      request,
      environment: env,
      onProgress: _progress.add,
      isCancelled: () => _cancelled,
    ).whenComplete(_progress.close);
  }

  final _progress = StreamController<FileProgress>.broadcast();
  var _cancelled = false;

  @override
  Stream<FileProgress> get progress => _progress.stream;

  @override
  late final Future<FileOperationResult> result;

  @override
  void cancel() => _cancelled = true;
}

class _IsolateJob implements FileOperationJob {
  _IsolateJob(
    FileOperationRequest request,
    FileOperationEnvironment environment,
  ) {
    final port = ReceivePort();
    port.listen((message) {
      switch (message) {
        case final SendPort control:
          _control = control;
          if (_cancelled) {
            control.send(true);
          }
        case final FileProgress progress:
          _progress.add(progress);
        case final FileOperationResult result:
          _result.complete(result);
          port.close();
          unawaited(_progress.close());
      }
    });
    final errors = RawReceivePort((Object? error) {
      if (!_result.isCompleted) {
        _result.complete(
          FileOperationResult(
            changes: const [],
            error: FileOperationError(
              kind: FileErrorKind.other,
              path: '',
              message: '$error',
            ),
          ),
        );
        port.close();
        unawaited(_progress.close());
      }
    });
    unawaited(
      Isolate.spawn(
        _main,
        (port.sendPort, request, environment),
        onError: errors.sendPort,
        debugName: 'file operation',
      ).whenComplete(() => _result.future.whenComplete(errors.close)),
    );
  }

  final _progress = StreamController<FileProgress>.broadcast();
  final _result = Completer<FileOperationResult>();
  SendPort? _control;
  var _cancelled = false;

  @override
  Stream<FileProgress> get progress => _progress.stream;

  @override
  Future<FileOperationResult> get result => _result.future;

  @override
  void cancel() {
    _cancelled = true;
    _control?.send(true);
  }

  static Future<void> _main(
    (SendPort, FileOperationRequest, FileOperationEnvironment) message,
  ) async {
    final (reply, request, environment) = message;
    final control = ReceivePort();
    var cancelled = false;
    control.listen((_) => cancelled = true);
    reply.send(control.sendPort);
    final result = await performFileOperation(
      request,
      environment: environment,
      onProgress: reply.send,
      isCancelled: () => cancelled,
    );
    control.close();
    Isolate.exit(reply, result);
  }
}
