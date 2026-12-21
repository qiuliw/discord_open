import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:discord_flutter/infrastructure/live_stream/x0x_room.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

typedef _Member = ({
  int endpoint,
  String name,
  bool muted,
  bool camera,
  bool screen
});

void main() => runApp(
      MaterialApp(
        title: 'Local voice',
        theme: ThemeData.dark(useMaterial3: true),
        home: const LocalVoiceRoom(),
      ),
    );

class LocalVoiceRoom extends StatefulWidget {
  const LocalVoiceRoom({super.key});

  @override
  State<LocalVoiceRoom> createState() => _LocalVoiceRoomState();
}

class _LocalVoiceRoomState extends State<LocalVoiceRoom> {
  final _name = TextEditingController();
  final _invite = TextEditingController();
  final _seeds = TextEditingController();
  final _port = TextEditingController(text: '42128');
  final _form = GlobalKey<FormState>();
  final _members = <String, _Member>{};
  final _frames = <(int, int), ui.Image>{};
  final _permissions = <String, String>{};
  X0xRoom? _room;
  Timer? _poll;
  List<String> _peerAddresses = [];
  String? _error;
  String? _boundAddress;
  bool _joining = false;
  bool _muted = true;
  bool _camera = false;
  bool _screen = false;
  int _session = 0;

  Future<void> _join({required bool create}) async {
    if (!_form.currentState!.validate()) return;
    final seeds = _seeds.text
        .split(RegExp(r'[\s,]+'))
        .where((seed) => seed.isNotEmpty)
        .toList();
    if (!create && (_invite.text.trim().isEmpty || seeds.isEmpty)) {
      setState(
          () => _error = 'Enter an invitation and a peer address to join.');
      return;
    }
    setState(() {
      _error = null;
      _joining = true;
    });
    try {
      final room = X0xRoom();
      _room = room;
      if (create) _invite.text = room.createInvite();
      final home = Platform.environment['HOME'];
      if (home == null) {
        throw StateError('Could not locate the identity directory.');
      }
      const headless = bool.fromEnvironment('X0X_HEADLESS');
      room.join({
        'invite': _invite.text.trim(),
        'name': _name.text.trim(),
        'identity_dir':
            '$home/Library/Application Support/discord_open/x0x/${_port.text.trim()}',
        'bind': '0.0.0.0:${_port.text.trim()}',
        'seeds': seeds,
        'native': {'device': !headless},
      });
      _poll = Timer.periodic(
          const Duration(milliseconds: 125), (_) => _readEvents());
    } catch (error) {
      _stop();
      if (mounted) {
        setState(() => _error = 'Could not open the local room. $error');
      }
    }
  }

  void _readEvents() {
    final room = _room;
    if (room == null) return;
    while (true) {
      final event = room.poll();
      if (event == null) break;
      final type = event['event'];
      if (type == 'closed' || type == 'fatal') {
        _stop();
        if (type == 'fatal') {
          setState(() => _error = event['message'] as String);
        }
        return;
      }
      setState(() {
        switch (type) {
          case 'ready':
            _boundAddress = event['bind'] as String;
            _muted = event['muted'] as bool;
            _joining = false;
            unawaited(_loadPeerAddresses());
          case 'member':
            _members[event['id'] as String] = (
              endpoint: event['endpoint'] as int,
              name: event['name'] as String,
              muted: event['muted'] as bool,
              camera: event['camera'] == true,
              screen: event['screen'] == true,
            );
          case 'left':
            final member = _members.remove(event['id']);
            if (member != null) {
              _frames.remove((member.endpoint, 1))?.dispose();
              _frames.remove((member.endpoint, 2))?.dispose();
            }
          case 'muted':
            _muted = event['muted'] as bool;
            _permissions.remove('microphone');
            _error = null;
          case 'video':
            if (event['track'] == 'camera') {
              _camera = event['enabled'] as bool;
            } else {
              _screen = event['enabled'] as bool;
            }
            _permissions.remove(event['track']);
            _error = null;
          case 'permission':
            _permissions[event['device'] as String] = event['message'] as String;
            _error = null;
          case 'error':
            _error = event['message'] as String;
        }
      });
    }
    for (final member in _members.values) {
      _refreshFrame(room, member.endpoint, 1, member.camera);
      _refreshFrame(room, member.endpoint, 2, member.screen);
    }
  }

  Future<void> _loadPeerAddresses() async {
    final session = _session;
    try {
      final interfaces =
          await NetworkInterface.list(type: InternetAddressType.IPv4);
      if (!mounted || session != _session) return;
      setState(() {
        _peerAddresses = {
          for (final interface in interfaces)
            for (final address in interface.addresses)
              if (!address.isLoopback && !address.isLinkLocal)
                '${address.address}:${_port.text}',
        }.toList();
      });
    } on SocketException {
      // The port remains visible when local interface enumeration is unavailable.
    }
  }

  void _refreshFrame(X0xRoom room, int endpoint, int lane, bool active) {
    final key = (endpoint, lane);
    final frame = room.frame(endpoint, lane);
    if (!active) {
      if (_frames.containsKey(key)) {
        setState(() => _frames.remove(key)?.dispose());
      }
      return;
    }
    if (frame == null) return;
    final session = _session;
    ui.decodeImageFromPixels(
      frame.pixels,
      frame.width,
      frame.height,
      ui.PixelFormat.bgra8888,
      (image) {
        if (!mounted ||
            session != _session ||
            !_members.values.any((member) =>
                member.endpoint == endpoint &&
                (lane == 1 ? member.camera : member.screen))) {
          image.dispose();
          return;
        }
        setState(() {
          _frames.remove(key)?.dispose();
          _frames[key] = image;
        });
      },
    );
  }

  void _video(String track, bool enabled) {
    try {
      _room?.command({'type': 'video', 'track': track, 'enabled': enabled});
    } catch (error) {
      setState(() => _error = error.toString());
    }
  }

  void _mute() {
    try {
      _room?.command({'type': 'mute', 'muted': !_muted});
    } catch (error) {
      setState(() => _error = error.toString());
    }
  }

  void _stop({bool redraw = true}) {
    _poll?.cancel();
    _poll = null;
    _room?.close();
    _room = null;
    _session++;
    _peerAddresses = [];
    for (final image in _frames.values) {
      image.dispose();
    }
    _frames.clear();
    _camera = false;
    _screen = false;
    _members.clear();
    _permissions.clear();
    _boundAddress = null;
    _joining = false;
    if (redraw && mounted) setState(() {});
  }

  Future<void> _copyInvite() async {
    await Clipboard.setData(ClipboardData(text: _invite.text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Room invitation copied')));
  }

  @override
  void dispose() {
    _stop(redraw: false);
    _name.dispose();
    _invite.dispose();
    _seeds.dispose();
    _port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final joined = _boundAddress != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Local voice')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(24),
              shrinkWrap: true,
              children: [
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      error,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                if (joined) ...[
                  for (final message in _permissions.values)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(message),
                    ),
                  Text('Participants',
                      style: Theme.of(context).textTheme.titleLarge),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${_name.text} (you)'),
                    leading: Icon(_muted ? Icons.mic_off : Icons.mic),
                    subtitle: Text(_muted ? 'Muted' : 'Microphone on'),
                  ),
                  for (final member in _members.values) ...[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(member.muted ? Icons.mic_off : Icons.mic),
                      title: Text(member.name),
                      subtitle: Text(member.muted ? 'Muted' : 'Microphone on'),
                    ),
                    if (_frames[(member.endpoint, 1)] case final image?)
                      Semantics(
                        label: '${member.name}’s camera',
                        child: RawImage(
                            image: image, height: 210, fit: BoxFit.contain),
                      ),
                    if (_frames[(member.endpoint, 2)] case final image?)
                      Semantics(
                        label: '${member.name}’s shared display',
                        child: RawImage(
                            image: image, height: 270, fit: BoxFit.contain),
                      ),
                  ],
                  if (_peerAddresses.isEmpty)
                    Text('Local UDP port ${_port.text}'),
                  for (final address in _peerAddresses)
                    SelectableText(address,
                        semanticsLabel: 'Peer address $address'),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _mute,
                        icon: Icon(_muted ? Icons.mic : Icons.mic_off),
                        label: Text(_muted ? 'Unmute' : 'Mute'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _video('camera', !_camera),
                        icon:
                            Icon(_camera ? Icons.videocam_off : Icons.videocam),
                        label: Text(_camera ? 'Stop camera' : 'Start camera'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _video('screen', !_screen),
                        icon: const Icon(Icons.screen_share),
                        label: Text(_screen ? 'Stop sharing' : 'Share display'),
                      ),
                      OutlinedButton(
                          onPressed: _copyInvite,
                          child: const Text('Copy invitation')),
                      TextButton(
                          onPressed: _stop, child: const Text('Leave room')),
                    ],
                  ),
                ] else ...[
                  Form(
                    key: _form,
                    child: Column(
                      children: [
                        TextFormField(
                          controller: _name,
                          enabled: !_joining,
                          decoration:
                              const InputDecoration(labelText: 'Display name'),
                          validator: (value) =>
                              value == null || value.trim().isEmpty
                                  ? 'Enter a display name'
                                  : null,
                        ),
                        TextFormField(
                          controller: _invite,
                          enabled: !_joining,
                          obscureText: true,
                          enableSuggestions: false,
                          autocorrect: false,
                          decoration:
                              const InputDecoration(labelText: 'Invitation'),
                        ),
                        TextFormField(
                          controller: _seeds,
                          enabled: !_joining,
                          decoration: const InputDecoration(
                            labelText: 'Peer addresses',
                            helperText: 'For example, 192.168.1.20:42128',
                          ),
                        ),
                        TextFormField(
                          controller: _port,
                          enabled: !_joining,
                          decoration: const InputDecoration(
                              labelText: 'Local UDP port'),
                          keyboardType: TextInputType.number,
                          validator: (value) {
                            final port = int.tryParse(value?.trim() ?? '');
                            return port == null || port < 1024 || port > 65535
                                ? 'Enter a UDP port from 1024 to 65535'
                                : null;
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      FilledButton(
                        onPressed: _joining ? null : () => _join(create: true),
                        child: const Text('Create room'),
                      ),
                      OutlinedButton(
                        onPressed: _joining ? null : () => _join(create: false),
                        child: const Text('Join room'),
                      ),
                      if (_joining)
                        TextButton(
                            onPressed: _stop, child: const Text('Cancel')),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
