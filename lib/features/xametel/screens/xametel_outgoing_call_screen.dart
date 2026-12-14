import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/audio_service.dart'; // XAMETEL_RINGBACK_V1
import '../../../core/services/xametel_voice_service.dart';
import '../../../core/theme/app_theme.dart';

class XameTelOutgoingCallScreen extends ConsumerStatefulWidget {
  final String to;
  final String route; // XAMETEL_ROUTE_PARAM_V1
  final String callerId; // XAMETEL_CALL_OPTIONS_V1

  const XameTelOutgoingCallScreen({super.key, required this.to, this.route = 'phone', this.callerId = 'general'});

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
  // XAMETEL_RINGBACK_V1: own player for the ring-back tone, released on dispose
  final AudioService _tone = AudioService();
  bool _toneOn = false;
  bool _speakerOn = false; // XAMETEL_SPEAKER_V1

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
          if (!_connected && !_toneOn) { _toneOn = true; _tone.playOutgoing(); } // XAMETEL_RINGBACK_V1
          break;
        case 'call_connected':
          _stopTone(); // XAMETEL_RINGBACK_V1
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
      final ok = await service.placeCall(widget.to, route: widget.route, callerId: widget.callerId);
      if (!ok) _fail('Could not start the call');
    });
  }

  void _fail(String message) {
    _stopTone(); // XAMETEL_RINGBACK_V1
    if (_closed || !mounted) return;
    setState(() => _status = message);
    Future.delayed(const Duration(seconds: 2), _close);
  }

  Future<void> _end() async {
    // XAMETEL_HANGUP_RINGING_V1: allow hang-up before the call has a callSid (connecting/ringing)
    if (_ending || _closed) return;
    setState(() => _ending = true);
    final ok = await ref
        .read(xameTelVoiceServiceProvider)
        .disconnectActiveCall(_callSid);
    if (!ok && mounted) setState(() => _ending = false);
    // XAMETEL_HANGUP_RINGING_V1: if the native hang-up succeeded but no disconnect event closes the screen, close it
    if (ok) Future.delayed(const Duration(seconds: 3), _close);
  }

  // XAMETEL_RINGBACK_V1
  void _stopTone() {
    if (!_toneOn) return;
    _toneOn = false;
    _tone.stopOutgoing();
  }

  // XAMETEL_SPEAKER_V1
  Future<void> _toggleSpeaker() async {
    final next = !_speakerOn;
    final ok = await ref.read(xameTelVoiceServiceProvider).setSpeaker(next);
    if (ok && mounted) setState(() => _speakerOn = next);
  }

  void _close() {
    _stopTone(); // XAMETEL_RINGBACK_V1
    if (_speakerOn) { _speakerOn = false; ref.read(xameTelVoiceServiceProvider).setSpeaker(false); } // XAMETEL_SPEAKER_V1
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
    _stopTone(); // XAMETEL_RINGBACK_V1
    _tone.dispose();
    super.dispose();
  }

  // XAMETEL_SPEAKER_V1: round 64px call button with a label underneath
  Widget _roundBtn({required IconData icon, required String label, required Color bg, required Color fg, VoidCallback? onTap}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 64,
          height: 64,
          child: Material(
            color: bg,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: Icon(icon, color: fg, size: 28),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(label, style: TextStyle(color: context.xText.withOpacity(0.7), fontSize: 13)),
      ],
    );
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
              // XAMETEL_SPEAKER_V1: Speaker and End side by side; End shown from Connecting (XAMETEL_HANGUP_RINGING_V1)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _roundBtn(
                    icon: _speakerOn ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                    label: 'Speaker',
                    bg: _speakerOn ? Theme.of(context).colorScheme.primary : context.xCard,
                    fg: _speakerOn ? Colors.white : context.xText,
                    onTap: _toggleSpeaker,
                  ),
                  const SizedBox(width: 64),
                  _roundBtn(
                    icon: Icons.call_end,
                    label: 'End',
                    bg: _ending ? Colors.red.withOpacity(0.5) : Colors.red,
                    fg: Colors.white,
                    onTap: _ending ? null : _end,
                  ),
                ],
              ),
              const SizedBox(height: 48),
            ],
          ),
        ),
      ),
    );
  }
}
