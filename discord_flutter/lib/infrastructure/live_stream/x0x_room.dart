import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

typedef Json = Map<String, dynamic>;

class X0xRoom {
  X0xRoom() {
    const override = String.fromEnvironment('X0X_LIBRARY');
    final directory = File(Platform.resolvedExecutable).parent.parent;
    final api = DynamicLibrary.open(
      override.isEmpty
          ? '${directory.path}/Frameworks/liblivekit_x0x.dylib'
          : override,
    );
    _createInvite = api.lookupFunction<Pointer<Uint8> Function(),
        Pointer<Uint8> Function()>('x0x_room_invite');
    _start = api.lookupFunction<Pointer<Void> Function(Pointer<Uint8>),
        Pointer<Void> Function(Pointer<Uint8>)>('x0x_room_start');
    _write = api.lookupFunction<Bool Function(Pointer<Void>, Pointer<Uint8>),
        bool Function(Pointer<Void>, Pointer<Uint8>)>('x0x_room_command');
    _read = api.lookupFunction<Pointer<Uint8> Function(Pointer<Void>),
        Pointer<Uint8> Function(Pointer<Void>)>('x0x_room_poll');
    _release = api.lookupFunction<Void Function(Pointer<Void>),
        void Function(Pointer<Void>)>('x0x_room_close');
    _free = api.lookupFunction<Void Function(Pointer<Uint8>),
        void Function(Pointer<Uint8>)>('x0x_room_free');
    _frame = api.lookupFunction<
        Pointer<Uint8> Function(Pointer<Void>, Uint64, Int32, Pointer<Uint32>),
        Pointer<Uint8> Function(
            Pointer<Void>, int, int, Pointer<Uint32>)>('x0x_room_frame');
    _freeFrame = api.lookupFunction<Void Function(Pointer<Uint8>, Size),
        void Function(Pointer<Uint8>, int)>('x0x_room_free_frame');
  }

  static final _malloc = DynamicLibrary.process().lookupFunction<
      Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>('malloc');
  static final _deallocate = DynamicLibrary.process().lookupFunction<
      Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>(
    'free',
  );

  late final Pointer<Uint8> Function() _createInvite;
  late final Pointer<Void> Function(Pointer<Uint8>) _start;
  late final bool Function(Pointer<Void>, Pointer<Uint8>) _write;
  late final Pointer<Uint8> Function(Pointer<Void>) _read;
  late final void Function(Pointer<Void>) _release;
  late final void Function(Pointer<Uint8>) _free;
  late final Pointer<Uint8> Function(Pointer<Void>, int, int, Pointer<Uint32>)
      _frame;
  late final void Function(Pointer<Uint8>, int) _freeFrame;
  Pointer<Void> _room = nullptr;

  String createInvite() =>
      _take(_createInvite()) ??
      (throw StateError('Could not create a room invitation.'));

  void join(Json config) {
    if (_room != nullptr) throw StateError('A room is already open.');
    _room = _withJson(config, _start);
    if (_room == nullptr) throw StateError('Could not start the local room.');
  }

  Json? poll() {
    if (_room == nullptr) return null;
    final event = _take(_read(_room));
    return event == null ? null : jsonDecode(event) as Json;
  }

  ({int width, int height, Uint8List pixels})? frame(int endpoint, int lane) {
    if (_room == nullptr) return null;
    final memory = _malloc(8);
    if (memory == nullptr) return null;
    final dimensions = memory.cast<Uint32>();
    try {
      final frame = _frame(_room, endpoint, lane, dimensions);
      if (frame == nullptr) return null;
      final width = dimensions[0];
      final height = dimensions[1];
      final size = width * height * 4;
      try {
        return (
          width: width,
          height: height,
          pixels: Uint8List.fromList(frame.asTypedList(size))
        );
      } finally {
        _freeFrame(frame, size);
      }
    } finally {
      _deallocate(memory);
    }
  }

  void command(Json command) {
    if (_room == nullptr || !_withJson(command, (arg) => _write(_room, arg))) {
      throw StateError('Could not send the room command.');
    }
  }

  void close() {
    if (_room == nullptr) return;
    final room = _room;
    _room = nullptr;
    _release(room);
  }

  String? _take(Pointer<Uint8> value) {
    if (value == nullptr) return null;
    try {
      var size = 0;
      while (value[size] != 0) {
        size++;
      }
      return utf8.decode(value.asTypedList(size));
    } finally {
      _free(value);
    }
  }

  T _withJson<T>(Json value, T Function(Pointer<Uint8>) call) {
    final bytes = utf8.encode(jsonEncode(value));
    final arg = _malloc(bytes.length + 1);
    if (arg == nullptr) throw StateError('Could not allocate a room message.');
    try {
      arg.asTypedList(bytes.length).setAll(0, bytes);
      arg[bytes.length] = 0;
      return call(arg);
    } finally {
      _deallocate(arg);
    }
  }
}
