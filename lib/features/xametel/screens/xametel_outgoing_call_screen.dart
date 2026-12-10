import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/xametel_voice_service.dart';
import '../../../core/theme/app_theme.dart';

class XameTelOutgoingCallScreen extends ConsumerStatefulWidget {
  final String to;
  final String route; // XAMETEL_ROUTE_PARAM_V1

  const XameTelOutgoingCallScreen({super.key, required this.to, this.route = 'phone'});

  @override
  ConsumerState<XameTelOutgoingCallScreen> createState() =>
      _XameTelOutgoingCallScreenState();
}

class _XameTelOutgoingCallScreenState
    extends ConsumerState<XameTelOutgoingCallScreen> {
  StreamSubscription<XameTelEvent>? _eventSub;
  Timer? _timer;

  String _callSid = '';
  String _status = 'Connecting…';
  int _seconds = 0;
  bool _connected = false;
  bool _closed = false;
  bool _ending = false;

  @override
  void initState() {
    super.initState();

    final service = ref.read(xameTelVoiceServiceProvider);

    _eventSub = service.events.listen((event) {
      if (!mounted || _closed || event.event == 'incoming_call') return;
      if (_callSid.isNotEmpty && event.callSid != _callSid) return;
      if (_callSid.isEmpty) setState(() => _callSid = event.callSid);

      switch (event.event) {
        case 'call_ringing':
          setState(() => _status = 'Ringing…');
          break;
        case 'call_connected':
          _timer?.cancel();
          _timer = Timer.periodic(const Duration(seconds: 1), (_) {
            if (mounted) setState(() => _seconds++);
          });
          setState(() {
            _connected = true;
            _status = 'Connected';
          });
          break;
        case 'call_reconnecting':
          setState(() => _status = 'Reconnecting…');
          break;
        case 'call_reconnected':
          setState(() => _status = 'Connected');
          break;
        case 'call_error':
          _fail('Call failed');
          break;
        case 'call_disconnected':
          _close();
          break;
      }
    });

    Future<void>(() async {
      final ok = await service.placeCall(widget.to, route: widget.route);
      if (!ok) _fail('Could not start the call');
    });
  }

  void _fail(String message) {
    if (_closed || !mounted) return;
    setState(() => _status = message);
    Future.delayed(const Duration(seconds: 2), _close);
  }

  Future<void> _end() async {
    if (_ending || _closed || _callSid.isEmpty) return;
    setState(() => _ending = true);
    final ok = await ref
        .read(xameTelVoiceServiceProvider)
        .disconnectActiveCall(_callSid);
    if (!ok && mounted) setState(() => _ending = false);
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    _timer?.cancel();
    Navigator.of(context).pop();
  }

  String get _clock {
    final m = (_seconds ~/ 60).toString().padLeft(2, '0');
    final s = (_seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: context.xBg,
        body: SafeArea(
          child: Column(
            children: [
              const SizedBox(width: double.infinity), // XAMETEL_CENTER_V1: full-width Column so children centre
              const Spacer(flex: 2),
              CircleAvatar(
                radius: 56,
                backgroundColor: context.xCard,
                child: Icon(Icons.call, size: 44, color: context.xText),
              ),
              const SizedBox(height: 24),
              Text(
                widget.to,
                style: TextStyle(
                  color: context.xText,
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _connected ? '$_status · $_clock' : _status,
                style: TextStyle(
                  color: context.xText.withOpacity(0.6),
                  fontSize: 15,
                ),
              ),
              const Spacer(flex: 3),
              if (_callSid.isNotEmpty)
                FloatingActionButton(
                  heroTag: 'xametel_end_call',
                  backgroundColor: Colors.red,
                  onPressed: _ending ? null : _end,
                  child: const Icon(Icons.call_end, color: Colors.white),
                ),
              const SizedBox(height: 48),
            ],
          ),
        ),
      ),
    );
  }
}
