import '../../../core/services/screen_awake.dart';
import 'dart:convert';
import 'dart:ui';
import 'package:http/http.dart' as http;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../core/services/webrtc_service.dart';
import '../../../core/services/cache_service.dart';
import '../../contacts/providers/contacts_provider.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/socket_service.dart';
import '../../../translate/translate_overlay.dart'; // XAME_TRANSLATE_V1
import '../../../core/theme/app_theme.dart';
import '../../../core/config/constants.dart';
import '../screen_share.dart';
import '../../calls/screens/conference_screen.dart';

class CallScreen extends ConsumerStatefulWidget {
  final String userId;
  final bool isVideo;
  final bool isIncoming;

  const CallScreen({
    super.key,
    required this.userId,
    this.isVideo = false,
    this.isIncoming = false,
  });

  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen> {
  bool _isMicMuted   = false;
  bool _isCamMuted   = false;
  bool _isHeld       = false; // I put other on hold
  bool _amHeld       = false; // other put me on hold
  bool _isSpeakerOn  = false;
  bool _isLocalMain  = false;
  bool _isScreenSharing = false;
  late ScreenShareService  _screenShare;
  bool _showControls = true;
  String? _callEndReason;
  Offset _thumbnailOffset = const Offset(20, 100);

  int    _seconds      = 0;
    final ValueNotifier<int> _secondsNotifier = ValueNotifier<int>(0);
  Timer? _timer;
  bool   _timerStarted = false;
  StreamSubscription? _callStateSub;
  StreamSubscription? _remoteStreamSub;
  StreamSubscription? _callEndReasonSub;
  StreamSubscription? _callHeldSub;
  StreamSubscription? _callResumedSub;

  @override
  void initState() {
    super.initState();
    ScreenAwake.acquire(this);
    final socket = ref.read(socketServiceProvider);
    final user   = ref.read(currentUserProvider);
    _screenShare = ScreenShareService(socket);
    TranslateOverlay.attach(context, ref, widget.userId, user?.xameId); // XAME_TRANSLATE_V1
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final service = ref.read(webRTCServiceProvider);
      if (!widget.isIncoming &&
          service.callStateStreamValue == CallState.idle) {
        service.startCall(widget.userId, widget.isVideo);
      } else if (service.callStateStreamValue == CallState.active ||
          service.callStateStreamValue == CallState.outgoing ||
          service.callStateStreamValue == CallState.incoming) {
        final elapsed = service.minimizedElapsedSeconds;
        if (elapsed > 0) {
          _seconds = elapsed;
        }
        service.restoreCall();
        if (service.callStateStreamValue == CallState.active &&
            !_timerStarted) {
          _startTimer();
        }
      }
      _callStateSub = service.callState.listen((s) async {
        if (!mounted) return;
        setState(() {});
        if (s == CallState.active && !_timerStarted) _startTimer();
        if (s == CallState.ended && mounted) {
          if (_callEndReason == null) {
            setState(() => _callEndReason = widget.isIncoming ? 'Call Ended' : 'Call Ended');
          }
          // Reward: credit call minutes
          if (_seconds >= 60) {
            try {
              final user = ref.read(currentUserProvider);
              if (user != null) {
                await http.post(
                  Uri.parse('${AppConstants.serverUrl}/api/rewards/call'),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'userId':          user.xameId,
                    'peerId':          widget.userId,
                    'durationSeconds': _seconds,
                    'callId':          ref.read(webRTCServiceProvider).currentCallId ?? '',
                  }),
                );
              }
            } catch (_) {}
          }
          // Record completed call bubble
          try {
            final user = ref.read(currentUserProvider);
            final service = ref.read(webRTCServiceProvider);
            if (user != null) {
              await CacheService.addCallRecord({
                'callId':      service.currentCallId ?? 'local_${DateTime.now().millisecondsSinceEpoch}',
                'callerId':   widget.isIncoming ? widget.userId : user.xameId,
                'recipientId': widget.isIncoming ? user.xameId : widget.userId,
                'callType':   widget.isVideo ? 'video' : 'voice',
                'status':     'completed',
                'startTime':  DateTime.now().subtract(Duration(seconds: _seconds)).toIso8601String(),
                'duration':   _seconds,
                'seen':       false,
              });
            }
          } catch (_) {}
          await Future.delayed(const Duration(seconds: 3));
          if (mounted) context.go('/contacts');
        }
      });
      _remoteStreamSub = service.remoteStream$.listen((_) {
        if (mounted) setState(() {});
      });
      _callEndReasonSub = service.callEndReasonStream.listen((reason) {
        if (!mounted || widget.isIncoming) return;
        switch (reason) {
          case 'declined':     setState(() => _callEndReason = 'Declined');            break;
          case 'no-answer':    setState(() => _callEndReason = 'No Answer');           break;
          case 'cancelled':    setState(() => _callEndReason = 'Cancelled');           break;
          case 'ended':        setState(() => _callEndReason = 'Call Ended');          break;
          case 'busy':         setState(() => _callEndReason = 'On Another Call');     break;
          case 'offline':      setState(() => _callEndReason = 'Unavailable');         break;
          case 'unreachable':  setState(() => _callEndReason = 'Not Reachable');       break;
        }
      });
      _callHeldSub = ref.read(socketServiceProvider).callHeld.listen((_) {
        if (mounted) setState(() => _amHeld = true);
      });
      _callResumedSub = ref.read(socketServiceProvider).callResumed.listen((_) {
        if (mounted) setState(() => _amHeld = false);
      });
    });
  }

  void _startTimer() {
    if (_timerStarted) return;
    _timerStarted = true;
    _secondsNotifier.value = _seconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      _seconds++;
      _secondsNotifier.value = _seconds;
    });
  }

  @override
  void dispose() {
    TranslateOverlay.detach(); // XAME_TRANSLATE_V1
    _callStateSub?.cancel();
    _remoteStreamSub?.cancel();
    _callEndReasonSub?.cancel();
    _callHeldSub?.cancel();
    _callResumedSub?.cancel();
    _timer?.cancel();
    _secondsNotifier.dispose();
    ScreenAwake.release(this);
    super.dispose();
  }

  String _fmt(int s) =>
      '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final webrtc   = ref.watch(webRTCServiceProvider);
    final hasRemote = webrtc.remoteRenderer.srcObject != null;
    final contacts  = ref.watch(contactsProvider).valueOrNull ?? [];
    final contact   = contacts.where((c) => c.id == widget.userId).firstOrNull;
    final name      = contact?.name ?? widget.userId;
    final photoUrl  = (contact?.isProfilePicHidden == true) ? null : contact?.profilePic;
    final initials  = name.trim().split(' ').take(2)
        .map((w) => w.isNotEmpty ? w[0].toUpperCase() : '').join();


    final topPad = MediaQuery.of(context).padding.top;
    final botPad = MediaQuery.of(context).padding.bottom;

    // Show end reason overlay
    if (_callEndReason != null) {
      return _endReasonScreen(_callEndReason!, photoUrl, name, initials);
    }

    final callContent = widget.isVideo
        ? _videoUI(webrtc, hasRemote, name, topPad, botPad)
        : _voiceUI(webrtc, name, photoUrl, initials, topPad, botPad);

    return Stack(
      fit: StackFit.expand,
      children: [
        callContent,

        // UI-only minimize control. It does NOT end or interrupt the call.
        Positioned(
          top: topPad + 10,
          left: 10,
          child: SafeArea(
            child: Material(
              color: Colors.black54,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () {
                  ref.read(webRTCServiceProvider).minimizeCall(
                    isIncoming: widget.isIncoming,
                    isVideo: widget.isVideo,
                    elapsedSeconds: _seconds,
                  );
                  context.go('/contacts');
                },
                child: const SizedBox(
                  width: 42,
                  height: 42,
                  child: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: Colors.white,
                    size: 28,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════
  // VIDEO CALL
  // ═══════════════════════════════════════════════════════════
  Widget _videoUI(WebRTCService webrtc, bool hasRemote, String name,
      double topPad, double botPad) {
    final showLocalFull = !hasRemote || _isLocalMain;

    return Scaffold(
      backgroundColor: Colors.black,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      body: GestureDetector(
        onTap: () => setState(() => _showControls = !_showControls),
        child: Stack(
          fit: StackFit.expand,
          children: [

            // ── Main video ──────────────────────────────────────────
            RTCVideoView(
              showLocalFull ? webrtc.localRenderer : webrtc.remoteRenderer,
              mirror: showLocalFull,
              objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
            ),

            // ── On Hold overlay (video) ──────────────────────────────
            if (_amHeld)
              Container(
                color: Colors.black.withOpacity(0.75),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.pause_circle_outline,
                          color: Colors.white, size: 64),
                      SizedBox(height: 16),
                      Text('Call on Hold',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.w600)),
                      SizedBox(height: 8),
                      Text('Waiting to resume...',
                          style: TextStyle(
                              color: Colors.white60, fontSize: 14)),
                    ],
                  ),
                ),
              ),

            // ── Connecting overlay ──────────────────────────────────
            if (!hasRemote)
              Positioned(
                bottom: botPad + 180, left: 0, right: 0,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  CircularProgressIndicator(
                      color: XameColors.darkSurface, strokeWidth: 1.5),
                  SizedBox(height: 14),
                  Text(
                      widget.isIncoming
                          ? 'Connecting...'
                          : webrtc.isRinging
                              ? 'Ringing...'
                              : 'Calling $name...',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 15)),
                ]),
              ),

            // ── PiP thumbnail ───────────────────────────────────────
            if (hasRemote)
              Positioned(
                top: _thumbnailOffset.dy,
                right: _thumbnailOffset.dx,
                child: GestureDetector(
                  onPanUpdate: (d) => setState(() =>
                      _thumbnailOffset += Offset(-d.delta.dx, d.delta.dy)),
                  onDoubleTap: () =>
                      setState(() => _isLocalMain = !_isLocalMain),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: SizedBox(
                      width: 110, height: 160,
                      child: RTCVideoView(
                        _isLocalMain
                            ? webrtc.remoteRenderer
                            : webrtc.localRenderer,
                        mirror: !_isLocalMain,
                        objectFit:
                            RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                      ),
                    ),
                  ),
                ),
              ),

            // ── Top bar ─────────────────────────────────────────────
            Positioned(
              top: 0, left: 0, right: 0,
              child: AnimatedOpacity(
                opacity: _showControls ? 1.0 : 0.0,
                duration: Duration(milliseconds: 250),
                child: Container(
                  padding: EdgeInsets.only(
                      top: topPad + 14, left: 16, right: 16, bottom: 24),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xBB000000), Colors.transparent],
                    ),
                  ),
                  child: Row(children: [
                    Expanded(child: Text(name,
                      style: TextStyle(color: Colors.white,
                          fontSize: 18, fontWeight: FontWeight.w600,
                          shadows: [Shadow(color: Colors.black, blurRadius: 8)]))),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: XameColors.darkSurface.withValues(alpha: 0.5)),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.circle,
                            color: XameColors.accent, size: 8),
                        SizedBox(width: 6),
                        ValueListenableBuilder<int>(
                          valueListenable: _secondsNotifier,
                          builder: (_, seconds, __) => Text(_fmt(seconds),
                            style: TextStyle(
                                color: Colors.white, fontSize: 13)),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),

            // ── Hold (left) + Add Call (right) ───────────────────────
            if (hasRemote)
              Positioned(
                bottom: botPad + 140, left: 16, right: 16,
                child: AnimatedOpacity(
                  opacity: _showControls ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 250),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _vBtn(_isHeld ? Icons.play_arrow : Icons.pause,
                          _isHeld, _isHeld ? 'Resume' : 'Hold', () {
                        setState(() => _isHeld = !_isHeld);
                        _isHeld ? webrtc.holdCall() : webrtc.resumeCall();
                      }),
                      GestureDetector(
                        onTap: _openAddCall,
                        child: Container(
                          width: 44, height: 44,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
                            boxShadow: [BoxShadow(
                              color: Colors.black.withValues(alpha: 0.3),
                              blurRadius: 8)],
                          ),
                          child: const Icon(Icons.person_add_outlined,
                              color: Colors.white, size: 20),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            // ── Bottom controls ─────────────────────────────────────
            Positioned(
              bottom: 0, left: 0, right: 0,
              child: AnimatedOpacity(
                opacity: _showControls ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 250),
                child: Container(
                  padding: EdgeInsets.only(
                      bottom: botPad + 36, left: 20, right: 20, top: 32),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [Color(0xBB000000), Colors.transparent],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // ── Bottom row: all controls ──
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _vBtn(Icons.mic_off, _isMicMuted, 'Mute', () {
                            setState(() => _isMicMuted = !_isMicMuted);
                            webrtc.localStream?.getAudioTracks()
                                .forEach((t) => t.enabled = !_isMicMuted);
                          }),
                          _vBtn(Icons.videocam_off, _isCamMuted, 'Camera', () {
                            setState(() => _isCamMuted = !_isCamMuted);
                            webrtc.localStream?.getVideoTracks()
                                .forEach((t) => t.enabled = !_isCamMuted);
                          }),
                          _vBtn(Icons.flip_camera_ios, false, 'Flip', () =>
                              webrtc.localStream?.getVideoTracks()[0].switchCamera()),
                          _vBtn(Icons.volume_up, _isSpeakerOn, 'Speaker', () {
                            setState(() => _isSpeakerOn = !_isSpeakerOn);
                            ref.read(webRTCServiceProvider).setSpeakerphone(_isSpeakerOn);
                          }),
                          _vBtn(Icons.screen_share_outlined, _isScreenSharing, "Share", _toggleScreenShare),
                          _endBtn(webrtc),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // VOICE CALL
  // ═══════════════════════════════════════════════════════════
  Widget _voiceUI(WebRTCService webrtc, String name, String? photoUrl,
      String initials, double topPad, double botPad) {

    final callState  = webrtc.callStateStreamValue;
    final isActive   = callState == CallState.active || _timerStarted;
    final statusText = isActive
        ? _fmt(_secondsNotifier.value)
        : callState == CallState.outgoing
            ? (webrtc.isRinging ? 'Ringing...' : 'Calling $name...')
            : 'Connecting...';

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [

          // ── Blurred background ──────────────────────────────────
          if (photoUrl != null)
            CachedNetworkImage(
              imageUrl: photoUrl,
              fit: BoxFit.cover,
              errorWidget: (_, __, ___) => _voiceBg(),
            )
          else
            _voiceBg(),

          BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 40, sigmaY: 40),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(0.35),
                    Colors.black.withOpacity(0.75),
                  ],
                ),
              ),
            ),
          ),

          // ── On Hold overlay ─────────────────────────────────
          if (_amHeld)
            Container(
              color: Colors.black.withOpacity(0.7),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.pause_circle_outline,
                        color: Colors.white, size: 64),
                    SizedBox(height: 16),
                    Text('Call on Hold',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w600)),
                    SizedBox(height: 8),
                    Text('Waiting for $name to resume...',
                        style: TextStyle(
                            color: Colors.white60, fontSize: 14)),
                  ],
                ),
              ),
            ),

          SafeArea(
            child: Column(children: [
              Spacer(flex: 2),

              // ── Avatar ───────────────────────────────────────────
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.0, end: 1.0),
                duration: Duration(milliseconds: 800),
                curve: Curves.easeOutCubic,
                builder: (_, v, child) => Transform.scale(
                    scale: v, child: Opacity(opacity: v, child: child)),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: Colors.white.withOpacity(0.3), width: 1.5),
                  ),
                  child: CircleAvatar(
                    radius: 75,
                    backgroundColor: XameColors.darkCard,
                    backgroundImage: photoUrl != null
                        ? CachedNetworkImageProvider(photoUrl) : null,
                    child: photoUrl == null
                        ? Text(initials,
                            style: TextStyle(fontSize: 45,
                                color: Colors.white,
                                fontWeight: FontWeight.bold))
                        : null,
                  ),
                ),
              ),

              SizedBox(height: 28),

              // ── Name ─────────────────────────────────────────────
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: TextStyle(color: Colors.white, fontSize: 34,
                      fontWeight: FontWeight.w900, letterSpacing: -0.5)),
              ),

              SizedBox(height: 12),

                // ── Status / timer ────────────────────────────────────
                ValueListenableBuilder<int>(
                  valueListenable: _secondsNotifier,
                  builder: (_, seconds, __) {
                    final displayStatusText =
                        isActive ? _fmt(seconds) : statusText;
                    return AnimatedSwitcher(
                      duration: Duration(milliseconds: 400),
                      child: Text(
                        displayStatusText,
                        key: ValueKey(displayStatusText),
                        style: TextStyle(
                          color: isActive
                              ? XameColors.accent
                              : Colors.white.withValues(alpha: 0.7),
                          fontSize: 18,
                          fontWeight: isActive
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    );
                  },
                ),

              const Spacer(flex: 3),

              AnimatedOpacity(
                opacity: _showControls ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 250),
                child: Padding(
                  padding: EdgeInsets.only(left: 40, right: 40, bottom: botPad + 48),
                  child: Column(
                    children: [
                      if (isActive)
                        Align(
                          alignment: Alignment.centerRight,
                          child: GestureDetector(
                            onTap: _openAddCall,
                            child: Container(
                              width: 42, height: 42,
                              margin: const EdgeInsets.only(bottom: 16),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(13),
                                border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
                                boxShadow: [BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.3),
                                  blurRadius: 8)],
                              ),
                              child: const Icon(Icons.person_add_outlined,
                                  color: Colors.white, size: 20),
                            ),
                          ),
                        ),
                      if (isActive) ...[
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _voiceBtn(
                              icon: _isHeld ? Icons.play_arrow : Icons.pause,
                              label: _isHeld ? 'Resume' : 'Hold',
                              active: _isHeld,
                              onTap: () {
                                setState(() => _isHeld = !_isHeld);
                                _isHeld ? webrtc.holdCall() : webrtc.resumeCall();
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _voiceBtn(
                            icon: _isMicMuted ? Icons.mic_off : Icons.mic,
                            label: _isMicMuted ? 'Unmute' : 'Mute',
                            active: _isMicMuted,
                            onTap: () {
                              setState(() => _isMicMuted = !_isMicMuted);
                              webrtc.localStream?.getAudioTracks()
                                  .forEach((t) => t.enabled = !_isMicMuted);
                            },
                          ),
                          _endBtn(webrtc, size: 76),
                          _voiceBtn(
                            icon: _isSpeakerOn ? Icons.volume_up : Icons.volume_off,
                            label: 'Speaker',
                            active: _isSpeakerOn,
                            onTap: () {
                              setState(() => _isSpeakerOn = !_isSpeakerOn);
                              ref.read(webRTCServiceProvider).setSpeakerphone(_isSpeakerOn);
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ]),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // SHARED WIDGETS
  // ═══════════════════════════════════════════════════════════
  Widget _endReasonScreen(String reason, String? photoUrl,
      String name, String initials) {
    final isDeclined = reason == 'Declined';
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(fit: StackFit.expand, children: [
        if (photoUrl != null)
          CachedNetworkImage(imageUrl: photoUrl, fit: BoxFit.cover,
            errorWidget: (_, __, ___) => _voiceBg())
        else
          _voiceBg(),
        BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 40, sigmaY: 40),
          child: Container(color: Colors.black.withOpacity(0.75)),
        ),
        Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(
            radius: 50,
            backgroundColor: XameColors.darkSurface,
            backgroundImage: photoUrl != null
                ? CachedNetworkImageProvider(photoUrl) : null,
            child: photoUrl == null
                ? Text(initials, style: TextStyle(
                    fontSize: 32, color: Colors.white,
                    fontWeight: FontWeight.w600))
                : null,
          ),
          SizedBox(height: 24),
          Text(name, style: TextStyle(color: Colors.white,
              fontSize: 22, fontWeight: FontWeight.w700)),
          SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
            decoration: BoxDecoration(
              color: isDeclined
                  ? Colors.red.withOpacity(0.15)
                  : Colors.white.withOpacity(0.1),
              borderRadius: BorderRadius.circular(30),
              border: Border.all(
                color: isDeclined
                    ? Colors.red.withOpacity(0.4)
                    : XameColors.darkSurface.withValues(alpha: 0.5)),
            ),
            child: Text(reason,
              style: TextStyle(
                color: isDeclined
                    ? XameColors.danger : Colors.white.withValues(alpha: 0.7),
                fontSize: 16,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
              )),
          ),
        ])),
      ]),
    );
  }

  Widget _voiceBg() => Container(
    decoration: const BoxDecoration(
      gradient: RadialGradient(
        center: Alignment.topCenter, radius: 1.4,
        colors: [XameColors.darkSurface, XameColors.darkSurface, Color(0xFF000000)],
      ),
    ),
  );

  Future<void> _toggleScreenShare() async {
    try {
      await _screenShare.toggle();
      setState(() => _isScreenSharing = _screenShare.isSharing);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Screen share failed: $e")));
    }
  }


  void _openConference() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const ConferenceScreen(),
      ),
    );
  }

  void _openAddCall() {
    final contacts = ref.read(contactsProvider).valueOrNull ?? [];
    final user     = ref.read(currentUserProvider);
    if (user == null) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _AddCallSheet(
        contacts:      contacts,
        currentUserId: user.xameId,
        onSelect: (contactId) {
          Navigator.pop(context);
          ref.read(webRTCServiceProvider).startCall(contactId, false);
        },
      ),
    );
  }
  Widget _vBtn(IconData icon, bool active, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 54, height: 54,
          decoration: BoxDecoration(
            color: active ? XameColors.primary.withValues(alpha: 0.2) : Colors.white.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          child: Icon(icon,
              color: active ? XameColors.primary : Colors.white, size: 22),
        ),
        SizedBox(height: 6),
        Text(label, style: TextStyle(
            color: Colors.white.withValues(alpha: 0.7), fontSize: 10)),
      ]),
    );
  }

  Widget _voiceBtn({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 62, height: 62,
          decoration: BoxDecoration(
            color: active ? XameColors.primary.withValues(alpha: 0.2) : Colors.white.withValues(alpha: 0.12),
            shape: BoxShape.circle,
            boxShadow: active ? [BoxShadow(
                color: XameColors.primary.withOpacity(0.3),
                blurRadius: 12, spreadRadius: 2)] : [],
          ),
          child: Icon(icon,
              color: active ? XameColors.primary : Colors.white, size: 26),
        ),
        SizedBox(height: 8),
        Text(label, style: TextStyle(
            color: Colors.white.withValues(alpha: 0.7), fontSize: 12)),
      ]),
    );
  }

  Widget _endBtn(WebRTCService webrtc, {double size = 62}) {
    return GestureDetector(
      onTap: () { webrtc.endCall(callerCancelled: !widget.isIncoming && !_timerStarted); context.go('/contacts'); },
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: size, height: size,
          decoration: BoxDecoration(
            color: XameColors.danger,
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(
                color: Colors.red.withOpacity(0.45),
                blurRadius: 20, spreadRadius: 3)],
          ),
          child: Icon(Icons.call_end, color: Colors.white,
              size: size * 0.48),
        ),
        SizedBox(height: 8),
        Text('End', style: TextStyle(
            color: Colors.white.withValues(alpha: 0.7), fontSize: 12)),
      ]),
    );
  }
}

// ── Add Call Sheet ────────────────────────────────────────────────────────────
class _AddCallSheet extends StatefulWidget {
  final List<ContactModel> contacts;
  final String currentUserId;
  final void Function(String contactId) onSelect;

  _AddCallSheet({required this.contacts, required this.currentUserId,
      required this.onSelect});

  @override
  State<_AddCallSheet> createState() => _AddCallSheetState();
}

class _AddCallSheetState extends State<_AddCallSheet> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.contacts
        .where((c) => c.id != widget.currentUserId)
        .where((c) => _search.isEmpty ||
            c.name.toLowerCase().contains(_search.toLowerCase()) ||
            c.id.toLowerCase().contains(_search.toLowerCase()))
        .toList();

    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (_, ctrl) => Container(
        decoration: BoxDecoration(
          color: context.xSurface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Column(children: [
              Center(child: Container(
                width: 36, height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(color: context.xMuted.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2)),
              )),
              Row(children: [
                Container(
                  width: 40, height: 40,
                  decoration: BoxDecoration(
                    color: context.xPrimary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.person_add_outlined,
                      color: context.xPrimary, size: 20),
                ),
                SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text('Add to Call', style: TextStyle(color: context.xText,
                      fontSize: 16, fontWeight: FontWeight.w700)),
                  Text('Select a contact to add',
                      style: TextStyle(color: context.xMuted, fontSize: 12)),
                ]),
              ]),
              SizedBox(height: 12),
              Container(
                decoration: BoxDecoration(
                  color: context.xCard,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: context.xMuted.withValues(alpha: 0.1)),
                ),
                child: TextField(
                  onChanged: (v) => setState(() => _search = v),
                  style: TextStyle(color: context.xText, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Search contacts...',
                    hintStyle: TextStyle(color: context.xMuted.withValues(alpha: 0.3)),
                    prefixIcon: Icon(Icons.search,
                        color: context.xMuted.withValues(alpha: 0.3), size: 18),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(
                        horizontal: 14, vertical: 11),
                  ),
                ),
              ),
              SizedBox(height: 8),
            ]),
          ),
          Expanded(
            child: ListView.separated(
              controller: ctrl,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
              itemCount: filtered.length,
              separatorBuilder: (_, __) => SizedBox(height: 8),
              itemBuilder: (_, i) {
                final c = filtered[i];
                return GestureDetector(
                  onTap: () => widget.onSelect(c.id),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: context.xCard,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: context.xMuted.withValues(alpha: 0.1)),
                    ),
                    child: Row(children: [
                      Container(
                        width: 40, height: 40,
                        decoration: BoxDecoration(
                          color: context.xPrimary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Center(child: Text(
                            c.name.isNotEmpty
                                ? c.name[0].toUpperCase() : '?',
                            style: TextStyle(
                                color: context.xPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 16))),
                      ),
                      SizedBox(width: 12),
                      Expanded(child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(c.name, style: TextStyle(
                              color: context.xText, fontSize: 14,
                              fontWeight: FontWeight.w600)),
                          Text(c.id, style: TextStyle(
                              color: context.xMuted, fontSize: 12)),
                        ],
                      )),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: context.xPrimary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                              color: context.xPrimary
                                  .withValues(alpha: 0.3)),
                        ),
                        child: Text('Add',
                            style: TextStyle(color: context.xPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600)),
                      ),
                    ]),
                  ),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}
