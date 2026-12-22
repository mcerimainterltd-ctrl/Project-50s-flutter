import 'package:app_links/app_links.dart';
import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:http/http.dart' as http;
import 'package:dio/dio.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:xamepage/core/config/constants.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'features/discovery/screens/collab_thread_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xamepage/core/config/router.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:xamepage/shared/widgets/share_to_contacts_sheet.dart';
import 'package:xamepage/core/services/app_lock_service.dart';
import 'package:xamepage/shared/widgets/pin_lock_screen.dart';
import 'dart:async';
import 'package:xamepage/core/services/socket_service.dart';
import 'package:xamepage/core/services/lifecycle_service.dart';
import 'package:xamepage/core/services/webrtc_service.dart';
import 'package:xamepage/core/services/auth_service.dart';
import 'package:xamepage/core/services/update_service.dart';
import 'package:xamepage/core/services/push_service.dart';
import 'package:xamepage/core/services/xametel_voice_service.dart';
import 'package:xamepage/shared/models/xame_user.dart';
import 'package:xamepage/core/theme/app_theme.dart';
import 'package:xamepage/features/contacts/providers/contacts_provider.dart';
import 'package:xamepage/features/calls/screens/call_history_screen.dart';
import 'package:xamepage/core/services/cache_service.dart';
import 'package:xamepage/core/services/storage_health_service.dart';


class XamePageApp extends ConsumerStatefulWidget {
  final String? initialDeepLink;
  const XamePageApp({super.key, this.initialDeepLink});
  @override
  ConsumerState<XamePageApp> createState() => _XamePageAppState();
}

class _XamePageAppState extends ConsumerState<XamePageApp> {
  StreamSubscription? _shareSub;
  StreamSubscription<String>? _forceLogoutSub;
  StreamSubscription<XameTelEvent>? _xameTelEventSub;
  DateTime? _hiddenAt;
  bool _showingLock = false;
  Timer? _inactivityTimer;

  void _showAppLock() {
    if (_showingLock) return;
    _showingLock = true;
    _inactivityTimer?.cancel();
    final router = ref.read(routerProvider);
    router.push('/app-lock').then((_) {
      _showingLock = false;
      _resetInactivityTimer();
    });
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    final lockState = ref.read(appLockProvider);
    if (!lockState.enabled || lockState.pin.isEmpty) return;
    _inactivityTimer = Timer(Duration(milliseconds: lockState.delayMs), _showAppLock);
  }

  @override
  void initState() {
    super.initState();
    _initShareListener();
    _initContactRequestListener();
    _initWalletRequestListener();
    _initWebCallRequestListener();
    _initXameTelListener();
    // Auto-connect socket as soon as user is available
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final socketService = ref.read(socketServiceProvider);

      _forceLogoutSub = socketService.forceLogout.listen((reason) async {
        debugPrint('🔐 Remote force-logout received: $reason');

        await ref.read(authServiceProvider).forceLogout();
        socketService.disconnect();

        if (mounted) {
          ref.read(currentUserProvider.notifier).state = null;
        }
      });

      final user = ref.read(currentUserProvider);
      if (user != null) {
        socketService.connect(user.xameId);
      }

      ref.listenManual(currentUserProvider, (prev, next) {
        if (next != null && prev?.xameId != next.xameId) {
          socketService.connect(next.xameId);
        }
      });
    });
    _loadOpenedCollabThreads().then((_) => _initCollabListener());
    Future.delayed(const Duration(seconds: 3), _checkPendingCollabThreads);
    // Also check on socket reconnect
    ref.read(socketServiceProvider).connectionState.listen((state) {
      if (state == SocketState.connected) {
        Future.delayed(const Duration(seconds: 2), _checkPendingCollabThreads);
        // Re-subscribe to collab accepted on every reconnect
        _collabAcceptedSub?.cancel();
        _collabAcceptedSub = ref.read(socketServiceProvider).collabAccepted.listen((data) {
          _handleCollabAccepted(data);
        });
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkForUpdate());
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkBatteryOptimization());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(storageHealthServiceProvider).checkNow();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _initFcmNavigation());
    // DEEPLINK_SPACES_V1: xamepage://spaces/<slug> while the app is already running
    AppLinks().uriLinkStream.listen((uri) {
      if (uri.scheme == 'xamepage' && uri.host == 'spaces' && uri.pathSegments.isNotEmpty) {
        final slug = uri.pathSegments.first;
        if (slug.isNotEmpty) ref.read(routerProvider).go('/spaces/$slug');
      }
    });
    if (widget.initialDeepLink != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(routerProvider).go(widget.initialDeepLink!);
      });
    }

    // App lock — listen to lifecycle
    SystemChannels.lifecycle.setMessageHandler((msg) async {
      final lockState = ref.read(appLockProvider);
      if (!lockState.enabled || lockState.pin.isEmpty) return null;
      if (msg == 'AppLifecycleState.paused') {
        _hiddenAt = DateTime.now();
        _inactivityTimer?.cancel();
      } else if (msg == 'AppLifecycleState.resumed') {
        if (_showingLock) return null;
        final hidden = _hiddenAt;
        _hiddenAt = null;
        if (hidden != null) {
          final elapsed = DateTime.now().difference(hidden).inMilliseconds;
          if (elapsed >= lockState.delayMs) {
            _showAppLock();
            return null;
          }
        }
        _resetInactivityTimer();
      }
      return null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _resetInactivityTimer());

    // Initialize lifecycle service — handles reconnect on network/resume
    ref.read(lifecycleServiceProvider);
    ref.read(xameTelVoiceServiceProvider);

    // Listen for calls in a dedicated listener, not the build method
    // Eager load all data immediately
    Future.microtask(() async {
      // Load contacts immediately
      try { ref.read(contactsProvider); } catch (_) {}
      // Start heartbeat immediately on app start
      final user = ref.read(currentUserProvider);
      if (user != null) {
        ref.read(socketServiceProvider).startHeartbeat(user.xameId);
        await ref.read(authServiceProvider).startNativePresence();
        // Reward: daily login streak
        try {
          await http.post(
            Uri.parse('${AppConstants.serverUrl}/api/rewards/login'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'userId': user.xameId}),
          );
        } catch (_) {}
      }
    });

    Future.microtask(() {
      ref.read(webRTCServiceProvider).onIncomingCall.listen((incoming) {
        final router = ref.read(routerProvider);
        final location = router.routerDelegate.currentConfiguration.uri.toString();
        if (!incoming) {
          // Let IncomingCallScreen handle its own pop via _safePop()
          return;
        }
        // Guard: don't push if already on incoming-call screen
        if (location.contains('incoming-call')) return;
        // Guard: don't push full screen if user is in any chat — banner handles it
        if (location.contains('/chat/')) return;
        router.push("/incoming-call");
      });
    });
  }

  @override
  StreamSubscription? _shareSubscription;
  StreamSubscription? _contactRequestAcceptedSub;


  StreamSubscription? _walletRequestSub;
  StreamSubscription? _webCallRequestSub;
  StreamSubscription? _collabRequestSub;
  StreamSubscription? _collabAcceptedSub;
  StreamSubscription? _collabAuthorizedSub;
  StreamSubscription? _collabCancelledSub;
  StreamSubscription? _collabSubmittedSub;

  void _initXameTelListener() {
    _xameTelEventSub =
        ref.read(xameTelVoiceServiceProvider).events.listen((event) {
      if (!mounted || event.event != 'incoming_call') return;

      final router = ref.read(routerProvider);
      final location =
          router.routerDelegate.currentConfiguration.uri.toString();

      // Guard against duplicate XameTel incoming-call screens.
      if (location == '/xametel/incoming') return;

      router.push('/xametel/incoming', extra: event);
    });
  }

  void _initWalletRequestListener() {
    _walletRequestSub = ref.read(socketServiceProvider)
        .walletRequest.listen((data) {
      final fromName = data['fromName'] as String? ?? 'Someone';
      final amount   = data['amount'];
      final currency = data['currency'] as String? ?? 'NGN';
      // Heads-up notification with sound
      ref.read(pushServiceProvider).showAlertNotification(
        '🙏 Payment Request',
        '$fromName is requesting $currency $amount',
      );
      final fromId   = data['fromId']  as String? ?? '';
      final note     = data['note']    as String? ?? '';
      final router = ref.read(routerProvider);
      final ctx = router.routerDelegate.navigatorKey.currentContext;
      if (ctx == null) return;
      showModalBottomSheet(
        context: ctx,
        backgroundColor: const Color(0xFF111E2E),
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (_) => Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('💰 Payment Request',
                style: TextStyle(color: Colors.white,
                    fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 16),
            Text('$fromName is requesting',
                style: const TextStyle(color: Colors.white70, fontSize: 14)),
            const SizedBox(height: 8),
            Text('$currency $amount',
                style: const TextStyle(color: Color(0xFF00B0A0),
                    fontSize: 32, fontWeight: FontWeight.w800)),
            if (note.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('"$note"',
                  style: const TextStyle(color: Colors.white54, fontSize: 13)),
            ],
            const SizedBox(height: 20),
            Row(children: [
              Expanded(child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.white24),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Dismiss',
                    style: TextStyle(color: Colors.white54)))),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00B0A0),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                onPressed: () async {
                  Navigator.pop(ctx);
                  final user = ref.read(currentUserProvider);
                  if (user == null) return;
                  try {
                    final res = await http.post(
                      Uri.parse('${AppConstants.serverUrl}/api/wallet/p2p'),
                      headers: {'Content-Type': 'application/json'},
                      body: jsonEncode({
                        'senderId':    user.xameId,
                        'recipientId': fromId,
                        'amount':      amount,
                        'currency':    currency,
                        'note':        note,
                      }),
                    );
                    final d = jsonDecode(res.body);
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                        content: Text(d['success'] == true
                            ? 'Payment sent to $fromName'
                            : d['message'] ?? 'Payment failed'),
                      ));
                    }
                  } catch (_) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(content: Text('Payment failed — check connection')));
                    }
                  }
                },
                child: const Text('Pay Now',
                    style: TextStyle(color: Colors.black,
                        fontWeight: FontWeight.w700)))),
            ]),
          ]),
        ),
      );
    });
  }

  final Set<String> _openedCollabThreads = {};

  Future<void> _loadOpenedCollabThreads() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList('opened_collab_threads') ?? [];
    _openedCollabThreads.addAll(saved);
  }

  Future<void> _persistOpenedCollabThread(String threadId) async {
    _openedCollabThreads.add(threadId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('opened_collab_threads', _openedCollabThreads.toList());
  }

  Future<void> _checkPendingCollabThreads() async {
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    try {
      final res = await http.get(Uri.parse(
        '${AppConstants.serverUrl}/api/discover/collab/my-threads?userId=${user.xameId}'));
      final data = jsonDecode(res.body);
      if (data['success'] != true) return;
      final threads = data['threads'] as List;
      if (threads.isEmpty) return;
      // Find threads where user is requester, status active, not yet opened,
      // and created more than 60 seconds ago (socket would have delivered if online)
      final now = DateTime.now();
      final pending = threads.where((t) {
        if (t['requesterId'] != user.xameId) return false;
        if (t['status'] != 'active') return false;
        if (_openedCollabThreads.contains(t['threadId'] as String)) return false;
        final createdAt = DateTime.tryParse(t['createdAt']?.toString() ?? '');
        if (createdAt == null) return false;
        return now.difference(createdAt).inSeconds > 10;
      }).toList();
      if (pending.isEmpty) return;
      final ctx = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (ctx == null) return;
      final thread = pending.first;
      final threadId = thread['threadId'] as String;
      final postId = thread['postId'] as String? ?? '';
      _persistOpenedCollabThread(threadId);
      final postTitle = thread['postTitle'] as String? ?? '';
      // Show snackbar notification instead of auto-opening
      ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
        content: Text('🤝 Your collab on "$postTitle" was accepted! Tap to open.'),
        backgroundColor: const Color(0xFF1A3A3A),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: 'Open',
          textColor: const Color(0xFF00E5FF),
          onPressed: () => Navigator.of(ctx).push(MaterialPageRoute(
            builder: (_) => CollabThreadScreen(
              threadId:     threadId,
              postId:       postId,
              postTitle:    postTitle,
              postMediaUrl: thread['postMediaUrl'] as String? ?? '',
              otherUserId:  thread['authorId'] as String? ?? '',
              isAuthor:     false,
            )))),
      ));
    } catch (_) {}
  }

  void _handleCollabAccepted(Map<String, dynamic> data) {
    final postTitle    = data['postTitle']    as String? ?? 'your post';
    final postMediaUrl = data['postMediaUrl'] as String? ?? '';
    final threadId     = data['threadId']     as String? ?? '';
    _openedCollabThreads.add(threadId);
    ref.read(pushServiceProvider).showAlertNotification(
      '🎉 Collab Accepted!',
      'Your collab on "$postTitle" was accepted!',
    );
    final ctx = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
    if (ctx == null) return;
    ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
      content: Text('🤝 Your collab on "$postTitle" was accepted! Tap to open.'),
      backgroundColor: const Color(0xFF1A3A3A),
      duration: const Duration(seconds: 10),
      action: SnackBarAction(
        label: 'Open',
        textColor: const Color(0xFF00E5FF),
        onPressed: () => Navigator.of(ctx).push(MaterialPageRoute(
          builder: (_) => CollabThreadScreen(
            threadId:     threadId,
            postId:       data['postId'] as String? ?? '',
            postTitle:    postTitle,
            postMediaUrl: postMediaUrl,
            otherUserId:  '',
            isAuthor:     false,
          )))),
    ));
  }

  void _initCollabListener() {
    final socket = ref.read(socketServiceProvider);

    _collabRequestSub = socket.collabRequest.listen((data) {
      final requesterName  = data['requesterName']   as String? ?? 'Someone';
      final postTitle      = data['postTitle']        as String? ?? 'your post';
      final requesterAvatar = data['requesterAvatar'] as String? ?? '';
      final mediaUrl       = data['mediaUrl']         as String? ?? '';
      final postId         = data['postId']           as String? ?? '';
      final requesterId    = data['requesterId']      as String? ?? '';

      // Push notification so the author is alerted even if the app is backgrounded
      ref.read(pushServiceProvider).showAlertNotification(
        '🤝 Collab Request',
        '$requesterName wants to collab on "$postTitle"',
      );

      // In-app bottom sheet — mirrors _showCollabRequestSheet in xame_discover_screen
      final ctx = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (ctx == null) return;
      showModalBottomSheet(
        context: ctx,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (_) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF12121E),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 36, height: 4,
                decoration: BoxDecoration(color: Colors.white24,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            const Text('🤝 Collab Request',
                style: TextStyle(color: Colors.white, fontSize: 18,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 16),
            Row(children: [
              Container(width: 48, height: 48,
                decoration: BoxDecoration(shape: BoxShape.circle,
                    border: Border.all(color: const Color(0xFF00E5FF), width: 1.5)),
                child: ClipOval(child: requesterAvatar.isNotEmpty
                    ? CachedNetworkImage(imageUrl: requesterAvatar, fit: BoxFit.cover)
                    : Container(color: const Color(0xFF1A2E2E),
                        child: const Icon(Icons.person, color: Colors.white54)))),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(requesterName, style: const TextStyle(color: Colors.white,
                    fontSize: 15, fontWeight: FontWeight.w700)),
                Text('wants to collab on "$postTitle"',
                    style: const TextStyle(color: Colors.white54, fontSize: 12)),
              ])),
            ]),
            if (mediaUrl.isNotEmpty) ...[
              const SizedBox(height: 16),
              ClipRRect(borderRadius: BorderRadius.circular(12),
                child: CachedNetworkImage(imageUrl: mediaUrl,
                    height: 160, width: double.infinity, fit: BoxFit.cover,
                    errorWidget: (_, __, ___) => Container(height: 160,
                        color: const Color(0xFF1A1A2E),
                        child: const Icon(Icons.image_outlined,
                            color: Colors.white24, size: 40)))),
            ],
            const SizedBox(height: 20),
            Row(children: [
              Expanded(child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.white24),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Decline',
                    style: TextStyle(color: Colors.white54)))),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00E5FF),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                onPressed: () async {
                  Navigator.pop(ctx);
                  try {
                    final res = await http.post(
                      Uri.parse('${AppConstants.serverUrl}/api/discover/collab/accept'),
                      headers: {'Content-Type': 'application/json'},
                      body: jsonEncode({
                        'postId':      postId,
                        'authorId':    ref.read(currentUserProvider)?.xameId ?? '',
                        'requesterId': requesterId,
                      }),
                    );
                    final data = jsonDecode(res.body);
                    if (data['success'] == true && ctx.mounted) {
                      Navigator.of(ctx).push(MaterialPageRoute(
                        builder: (_) => CollabThreadScreen(
                          threadId:     data['threadId'] as String,
                          postId:       postId,
                          postTitle:    postTitle,
                          postMediaUrl: mediaUrl,
                          otherUserId:  requesterId,
                          isAuthor:     true,
                        )));
                    }
                  } catch (_) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
                        content: Text('Failed to accept collab'),
                        backgroundColor: Colors.redAccent,
                      ));
                    }
                  }
                },
                child: const Text('Accept 🤝',
                    style: TextStyle(color: Colors.black,
                        fontWeight: FontWeight.w700)))),
            ]),
          ]),
        ),
      );
    });

    _collabAcceptedSub = socket.collabAccepted.listen(_handleCollabAccepted);
    _collabAuthorizedSub = socket.collabAuthorized.listen((data) {
      final title = data['postTitle'] as String? ?? 'your post';
      ref.read(pushServiceProvider).showAlertNotification(
        '🤝 Collab Authorized',
        'Your collab on "\$title" was authorized — you can now submit your part',
      );
    });
    _collabSubmittedSub = socket.collabSubmitted.listen((data) {
      final title = data['postTitle'] as String? ?? 'your post';
      ref.read(pushServiceProvider).showAlertNotification(
        '🤝 Collab Submitted',
        'A contribution was submitted for "\$title" — review it now',
      );
    });
    _collabCancelledSub = socket.collabCancelled.listen((data) {
      ref.read(pushServiceProvider).showAlertNotification(
        '❌ Collab Cancelled',
        'A collab you were part of was cancelled by the other party',
      );
    });
  }

  void _initWebCallRequestListener() {
    _webCallRequestSub = ref.read(socketServiceProvider)
        .webCallRequest.listen((data) {
      final fromName = data['fromName'] as String? ?? 'Someone';

      // Native notification only.
      // Do NOT launch https://app.xamepage.com/web-call/... here:
      // that deliberately sends an installed XamePage user back
      // into the old PWA.
      ref.read(pushServiceProvider).showAlertNotification(
        '📞 Web Call',
        '$fromName wants to call you on XamePage',
      );

      debugPrint(
        'Native web call request received from $fromName: $data',
      );
    });
  }

  void _initContactRequestListener() {
    // Incoming contact request
    ref.read(socketServiceProvider).contactRequest.listen((data) {
      final name = data['fromName'] as String? ?? 'Someone';
      ref.read(pushServiceProvider).showAlertNotification(
        '👤 Contact Request',
        '$name wants to connect with you',
      );
    });
    // Contact request accepted
    _contactRequestAcceptedSub = ref.read(socketServiceProvider)
        .contactRequestAccepted.listen((data) {
      ref.invalidate(contactsProvider);
      final name = data['byName'] as String? ?? 'Someone';
      ref.read(pushServiceProvider).showAlertNotification(
        '✅ Contact Request Accepted',
        '$name accepted your contact request',
      );
    });
  }

  Future<void> _checkForUpdate() async {
    if (!mounted) return;
    await UpdateService.checkForUpdate(context);
  }

  Future<void> _checkBatteryOptimization() async {
    if (!mounted) return;
    final prefs = await SharedPreferences.getInstance();
    final shownVersion = prefs.getString('battery_prompt_version') ?? '';
    final info = await PackageInfo.fromPlatform();
    if (shownVersion == info.version) return;
    // Check if already exempted via native bridge
    try {
      const bridge = MethodChannel('com.xamepage.app/android_bridge');
      final exempt = await bridge.invokeMethod<bool>('isBatteryOptimized') ?? false;
      if (!exempt) return; // already optimized — skip
    } catch (_) {}
    if (!mounted) return;
    await prefs.setString('battery_prompt_version', info.version);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF12121A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(children: const [
          Text('⚡', style: TextStyle(fontSize: 22)),
          SizedBox(width: 8),
          Text('Stay Reachable', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
        ]),
        content: const Text(
          'To receive calls and messages at all times, allow XamePage to run in the background.\n\nTap \'Fix Now\' and follow the steps - it takes less than a minute.',
          style: TextStyle(color: Colors.white60, fontSize: 13, height: 1.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later', style: TextStyle(color: Colors.white38))),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              const MethodChannel('com.xamepage.app/android_bridge')
                  .invokeMethod('openBatterySettings');
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF00BCD4),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
            child: const Text('Fix Now', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }

  Future<void> _initFcmNavigation() async {
    final router = ref.read(routerProvider);

    // App opened from terminated state via notification
    final initial = await FirebaseMessaging.instance.getInitialMessage();
    if (initial != null) {
      final type = initial.data['type'];
      if (type == 'xamepage_news' || type == 'app_update') {
        router.go('/discovery');
      } else if (type == 'message') {
        final senderId = initial.data['senderId']?.toString().trim();
        if (senderId != null && senderId.isNotEmpty) {
          router.go('/chat/$senderId');
        }
      }
    }

    // App opened from background via notification tap
    FirebaseMessaging.onMessageOpenedApp.listen((msg) {
      final type = msg.data['type'];
      if (type == 'xamepage_news' || type == 'app_update') {
        router.go('/discovery');
      } else if (type == 'message') {
        final senderId = msg.data['senderId']?.toString().trim();
        if (senderId != null && senderId.isNotEmpty) {
          router.go('/chat/$senderId');
        }
      }
    });
  }

  void _initShareListener() {
    // Handle sharing when app is already open
    _shareSubscription = ReceiveSharingIntent.instance.getMediaStream().listen(
      (List<SharedMediaFile> files) {
        if (files.isEmpty) return;
        _handleSharedFiles(files);
      },
    );
    // Handle sharing when app is launched from share
    ReceiveSharingIntent.instance.getInitialMedia().then(
      (List<SharedMediaFile> files) {
        if (files.isEmpty) return;
        _handleSharedFiles(files);
        ReceiveSharingIntent.instance.reset();
      },
    );
  }

  // XAMEPAGE_SHARE_MULTI_V1: choose one or several contacts, then Send, or Open chat to check first.
  Future<void> _handleSharedFiles(List<SharedMediaFile> files) async {
    final router = ref.read(routerProvider);
    final contacts = ref.read(contactsProvider).valueOrNull ?? [];
    final sheetContext = router.routerDelegate.navigatorKey.currentContext;
    if (contacts.isEmpty || sheetContext == null) return;
    final choice = await showModalBottomSheet<ShareChoice>(
      context: sheetContext,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1A2332),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => ShareToContactsSheet(
        files: files,
        contacts: [for (final c in contacts) (id: c.id, name: c.name)],
      ),
    );
    if (choice == null || choice.ids.isEmpty || !mounted) return;
    final picked = choice.ids;
    if (choice.openChat) {
      router.push('/chat/${picked.first}', extra: {'sharedFiles': files});
      return;
    }
    if (!sheetContext.mounted) return;

    // XAMEPAGE_SHARE_RETURN_V1: once the server confirms everything, go back to the app the share came from.
    final names = {for (final c in contacts) c.id: c.name};
    final navigator = Navigator.of(sheetContext, rootNavigator: true);
    final sending = DialogRoute<void>(
      context: sheetContext,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF1A2332),
        content: Row(children: [
          const SizedBox(width: 24, height: 24,
              child: CircularProgressIndicator(strokeWidth: 3, color: Color(0xFF00B0A0))),
          const SizedBox(width: 16),
          Expanded(child: Text(
              picked.length == 1 ? 'Sending to ${names[picked.first]}...' : 'Sending to ${picked.length} contacts...',
              style: const TextStyle(color: Colors.white))),
        ]),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Stay in XamePage', style: TextStyle(color: Color(0xFF00B0A0))),
          ),
        ],
      ),
    );
    unawaited(navigator.push(sending));
    List<String> unsent;
    try {
      unsent = await shareToChats(ref, picked, files);
    } catch (e) {
      debugPrint('XamePage share failed: $e');
      unsent = picked;
    }
    // Not current means the user chose to stay, or a call or the app lock is on top.
    final goBack = sending.isCurrent;
    if (sending.isActive) navigator.removeRoute(sending);
    if (sheetContext.mounted) {
      ScaffoldMessenger.maybeOf(sheetContext)?.showSnackBar(SnackBar(
        duration: Duration(seconds: unsent.isEmpty ? 2 : 10),
        content: Text(unsent.isEmpty
            ? 'Sent'
            : 'Not confirmed as sent to ${unsent.map((id) => names[id] ?? id).join(', ')}. Check the chat before sending again.'),
      ));
    }
    if (unsent.isNotEmpty || !goBack) return;
    try {
      await const MethodChannel('com.xamepage.app/android_bridge').invokeMethod('returnToPreviousApp');
    } catch (_) {} // iPhone: no such option, so XamePage stays open
  }

  @override
  void dispose() {
    _forceLogoutSub?.cancel();
    _xameTelEventSub?.cancel();
    _shareSub?.cancel();
    _shareSubscription?.cancel();
    _contactRequestAcceptedSub?.cancel();
    _walletRequestSub?.cancel();
    _webCallRequestSub?.cancel();
    _collabRequestSub?.cancel();
    _collabAcceptedSub?.cancel();
    _collabAuthorizedSub?.cancel();
    _collabCancelledSub?.cancel();
    _collabSubmittedSub?.cancel();
    _inactivityTimer?.cancel();
    super.dispose();
  }

  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);

    // Pre-warm providers when user is logged in
    if (user != null) {
      Future.microtask(() {
        try {
          ref.read(contactsProvider);
          ref.read(callHistoryProvider(user.xameId));
          ref.read(pushServiceProvider);
        } catch (_) {}
      });
    }

    final theme = ref.watch(themeProvider);
    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      routerConfig: ref.watch(routerProvider),
      builder: (context, child) {
        return Stack(
          fit: StackFit.expand,
          children: [
            Builder(builder: (navCtx) { // NAVBAR_GLOBAL_V1
              final mq = MediaQuery.of(navCtx);
              final bar = (mq.viewPadding.bottom - mq.viewInsets.bottom)
                  .clamp(0.0, double.infinity).toDouble();
              return Padding(
                padding: EdgeInsets.only(bottom: bar),
                child: MediaQuery(
                  data: mq.copyWith(
                    padding: mq.padding.copyWith(bottom: 0),
                    viewPadding: mq.viewPadding.copyWith(bottom: 0),
                  ),
                  child: child ?? const SizedBox.shrink(),
                ),
              );
            }),
            const _StorageHealthOverlay(),
            const _ActiveCallMiniBar(),
          ],
        );
      },
      theme:      theme.toThemeData(),
      darkTheme:  theme.toThemeData(),
      themeMode:  theme.isDark ? ThemeMode.dark : ThemeMode.light,
    );
  }
}


class _StorageHealthOverlay extends ConsumerStatefulWidget {
  const _StorageHealthOverlay();

  @override
  ConsumerState<_StorageHealthOverlay> createState() =>
      _StorageHealthOverlayState();
}

class _StorageHealthOverlayState
    extends ConsumerState<_StorageHealthOverlay> {
  StorageHealthStatus _lastStatus = StorageHealthStatus.healthy;
  bool _dialogShowing = false;
  StorageHealthStatus? _dismissedStatus;
  StorageHealthStatus? _timerStatus;
  Timer? _autoHideTimer;
  // Below this much free space the banner stays on screen (cannot be dismissed).
  static const int _persistBelowBytes = 300 * 1024 * 1024;

  bool _isPersistent(StorageHealthService s) =>
      s.hasChecked && s.availableBytes > 0 && s.availableBytes < _persistBelowBytes;

  @override
  void dispose() {
    _autoHideTimer?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();

    ref.listenManual<StorageHealthService>(
      storageHealthServiceProvider,
      (previous, next) {
        if (!mounted) return;

        final status = next.status;
        final enteredCritical =
            status == StorageHealthStatus.critical &&
            _lastStatus != StorageHealthStatus.critical;

        _lastStatus = status;

        if (next.showBanner && !_isPersistent(next) && _timerStatus != status) {
          _timerStatus = status;
          _autoHideTimer?.cancel();
          _autoHideTimer = Timer(const Duration(seconds: 5), () {
            if (!mounted) return;
            setState(() => _dismissedStatus = status);
          });
        }

        if (enteredCritical) {
          _showCriticalStorageDialog(next);
        }
      },
    );
  }

  Future<void> _showCriticalStorageDialog(
      StorageHealthService storage) async {
    if (_dialogShowing || !mounted) return;

    _dialogShowing = true;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Critical storage'),
          content: Text(
            'Your device has only ${storage.availableText} available. '
            'Free storage to prevent problems with downloads, media, '
            'updates, and XamePage operation.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        );
      },
    );

    _dialogShowing = false;
  }

  @override
  Widget build(BuildContext context) {
    final storage = ref.watch(storageHealthServiceProvider);
    final persistent = _isPersistent(storage);

    if (!storage.showBanner ||
        (!persistent &&
            _dismissedStatus != null &&
            storage.status.index <= _dismissedStatus!.index)) {
      return const SizedBox.shrink();
    }

    final shownStatus = storage.status;
    final top = MediaQuery.of(context).padding.top + 8;

    return Positioned(
      top: top,
      left: 12,
      right: 12,
      child: Dismissible(
        key: ValueKey('storage_banner_${shownStatus.name}'),
        direction:
            persistent ? DismissDirection.none : DismissDirection.horizontal,
        onDismissed: (_) {
          if (!mounted) return;
          setState(() => _dismissedStatus = shownStatus);
        },
        child: Material(
          elevation: 6,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: Theme.of(context).colorScheme.surface,
              border: Border.all(
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.storage_rounded,
                  size: 22,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    storage.bannerMessage,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (!persistent)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () =>
                        setState(() => _dismissedStatus = shownStatus),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ActiveCallMiniBar extends ConsumerStatefulWidget {
  const _ActiveCallMiniBar();

  @override
  ConsumerState<_ActiveCallMiniBar> createState() =>
      _ActiveCallMiniBarState();
}

class _ActiveCallMiniBarState extends ConsumerState<_ActiveCallMiniBar> {
  StreamSubscription<bool>? _minimizedSub;
  Timer? _ticker;

  bool _visible = false;
  String? _userId;
  bool _isIncoming = false;
  bool _isVideo = false;
  int _baseSeconds = 0;
  DateTime? _startedAt;

  // Floating mini-call position, expressed as left/top offsets.
  Offset? _miniPosition;

  int get _elapsed {
    final started = _startedAt;
    if (started == null) return _baseSeconds;
    return _baseSeconds + DateTime.now().difference(started).inSeconds;
  }

  @override
  void initState() {
    super.initState();

    final service = ref.read(webRTCServiceProvider);

    if (service.isCallMinimized) {
      _capture(service);
      _visible = true;
      _startTicker();
    }

    _minimizedSub = service.callMinimizedStream.listen((minimized) {
      if (!mounted) return;

      if (minimized) {
        _capture(service);
        setState(() => _visible = true);
        _startTicker();
      } else {
        _stopTicker();
        setState(() => _visible = false);
      }
    });
  }

  void _capture(WebRTCService service) {
    _userId = service.currentRemoteUserId;
    _isIncoming = service.minimizedCallIsIncoming;
    _isVideo = service.minimizedCallIsVideo;
    _baseSeconds = service.minimizedElapsedSeconds;
    _startedAt = DateTime.now();
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _visible) {
        setState(() {});
      }
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  void _restore() {
    final service = ref.read(webRTCServiceProvider);
    final userId = service.currentRemoteUserId ?? _userId;

    if (userId == null || userId.isEmpty) return;

    final path =
        '/call/${Uri.encodeComponent(userId)}'
        '?video=$_isVideo&incoming=$_isIncoming';

    service.restoreCall();
      service.restoreCallAudio();
    ref.read(routerProvider).go(path);
  }

  @override
  void dispose() {
    _minimizedSub?.cancel();
    _stopTicker();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible || _userId == null) {
      return const SizedBox.shrink();
    }

    final contacts =
        ref.watch(contactsProvider).valueOrNull ?? [];

    final contact = contacts
        .where((c) => c.id == _userId)
        .firstOrNull;

    final name = contact?.name ?? _userId!;
    final screen = MediaQuery.sizeOf(context);
    final safeBottom = MediaQuery.paddingOf(context).bottom;

    const margin = 12.0;
    const miniHeight = 58.0;
    const maxMiniWidth = 360.0;

    final miniWidth =
        (screen.width - (margin * 2))
            .clamp(0.0, maxMiniWidth)
            .toDouble();

    final maxLeft =
        (screen.width - miniWidth - margin)
            .clamp(margin, double.infinity)
            .toDouble();

    final maxTop =
        (screen.height - miniHeight - margin)
            .clamp(margin, double.infinity)
            .toDouble();

    final defaultTop =
        (screen.height -
                miniHeight -
                safeBottom -
                76.0)
            .clamp(margin, maxTop)
            .toDouble();

    final position =
        _miniPosition ??
        Offset(margin, defaultTop);

    return Positioned(
      left: position.dx.clamp(margin, maxLeft).toDouble(),
      top: position.dy.clamp(margin, maxTop).toDouble(),
      child: SafeArea(
        top: false,
        bottom: false,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) {
            final current = _miniPosition ?? position;

            setState(() {
              _miniPosition = Offset(
                (current.dx + details.delta.dx)
                    .clamp(margin, maxLeft)
                    .toDouble(),
                (current.dy + details.delta.dy)
                    .clamp(margin, maxTop)
                    .toDouble(),
              );
            });
          },
          onTap: _restore,
          child: Material(
            color: Colors.black87,
            elevation: 12,
            borderRadius: BorderRadius.circular(18),
            child: SizedBox(
              width: miniWidth,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 15,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: const BoxDecoration(
                        color: Colors.greenAccent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Icon(
                      _isVideo
                          ? Icons.videocam_rounded
                          : Icons.call_rounded,
                      color: Colors.white,
                      size: 21,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      _formatMiniCallDuration(_elapsed),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Icon(
                      Icons.open_in_full_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

}

String _formatMiniCallDuration(int seconds) {
  final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
  final secs = (seconds % 60).toString().padLeft(2, '0');
  return '$minutes:$secs';
}
