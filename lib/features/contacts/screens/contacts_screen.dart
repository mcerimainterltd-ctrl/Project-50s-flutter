import 'dart:async';

import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';import 'package:dio/dio.dart';
import '../../discovery/screens/discovery_aura_feed.dart';
import '../../discovery/screens/xame_discover_screen.dart' show DiscoveryApiService, showCreateStorySheet;
import '../../discovery/widgets/story_viewer.dart';
import '../../../core/services/wallet_lock_service.dart';
import '../../../core/services/chat_lock_service.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../../core/services/cache_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../calls/screens/call_history_screen.dart';
import '../../tv/screens/xame_tv_page.dart';

import '../../calls/screens/calls_hub_screen.dart';
import '../../profile/screens/profile_screen.dart';
import '../../../screens/phone_screen.dart';
import '../../../screens/xame_pay_screen.dart';
import '../../settings/screens/settings_screen.dart';
import 'package:go_router/go_router.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/config/constants.dart';
import '../../../core/services/socket_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/xame_user.dart';
import '../providers/contacts_provider.dart';
import '../../../shared/widgets/pin_lock_screen.dart';
import '../../../core/services/wallet_lock_service.dart';
import '../../messaging/broadcast.dart';
import '../../messaging/screens/message_schedule_screen.dart';
import '../../messaging/groups.dart';
import '../../calling/call_schedule.dart';

class ContactsScreen extends ConsumerStatefulWidget {
  const ContactsScreen({super.key});
  @override
  ConsumerState<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends ConsumerState<ContactsScreen>
    with TickerProviderStateMixin {
  final _searchCtrl = TextEditingController();
  late TabController _tabCtrl;
  String _filter = '';
  int _tab = 0;
  bool _walletUnlocked = false;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: AppConstants.xamePayEnabled ? 5 : 4, vsync: this);
    _tabCtrl.addListener(() {
      if (_tabCtrl.index == 1 && _tabCtrl.indexIsChanging) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _tabCtrl.index = _tab;
          Navigator.of(context, rootNavigator: true).push(
            MaterialPageRoute(
              fullscreenDialog: true,
              builder: (_) => const XameTVPage(),
            ),
          );
        });
      } else {
        setState(() => _tab = _tabCtrl.index);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _connectSocket());
    _startAutoRefresh();
  }

  void _startAutoRefresh() {
    _refreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      final socket = ref.read(socketServiceProvider);
      final user   = ref.read(currentUserProvider);
      if (user == null) return;
      // Fallback contact/online refresh every 1 min via socket
      socket.emitGetContacts(user.xameId);
      socket.emitRequestOnlineUsers();
      // Refresh discovery dots every 5 min
      if (DateTime.now().minute % 5 == 0) {
        ref.read(contactsProvider.notifier).seedDiscoveryDots();
      }
    });
  }

  void _connectSocket() {
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    final socket = ref.read(socketServiceProvider);
    socket.connect(user.xameId);
    socket.startHeartbeat(user.xameId);
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _searchCtrl.dispose();
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _globalRefresh() async {
    final socket = ref.read(socketServiceProvider);
    final user = ref.read(currentUserProvider);
    if (user == null) return;

    // Reconnect socket if disconnected
    if (socket.currentUserId == null) {
      socket.connect(user.xameId);
    } else {
      socket.emitGetContacts(user.xameId);
      socket.emitGetChatHistory(user.xameId);
      socket.emitRequestOnlineUsers();
    }

    // Invalidate providers to trigger re-fetch
    ref.invalidate(contactsProvider);
    ref.invalidate(callHistoryProvider);
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    return Scaffold(
      backgroundColor: context.xBg,
      body: SafeArea(child: Column(children: [
        _buildHeader(user),
        Expanded(child: RefreshIndicator(
        onRefresh: _globalRefresh,
        color: XameColors.accent,
        backgroundColor: context.xCard,
        child: IndexedStack(index: _tab, children: [
          _ChatsTab(filter: _filter),
          const SizedBox.shrink(), // TV opens fullscreen via route
          Consumer(builder: (_, ref, __) {
            final self = ref.read(currentUserProvider);
            return DiscoveryAuraFeed(isTabActive: _tab == 2);
          }),
          Consumer(builder: (_, ref, __) { final u = ref.read(currentUserProvider); return PhoneScreen(
                    userId:       u?.xameId ?? '',
                    serverUrl:    'https://app.xamepage.com',
                    xameContacts: (ref.watch(contactsProvider).valueOrNull ?? [])
                        .map((c) => XameContact(
                              id:         c.id,
                              name:       c.name,
                              profilePic: c.profilePic,
                            ))
                        .toList(),
                  ); }),
          Consumer(builder: (ctx, ref, __) {
              final u        = ref.read(currentUserProvider);
              final lockState = ref.watch(walletLockProvider);
              if (lockState.enabled && !_walletUnlocked) {
                return PinLockScreen(
                  title:      'XamePay Wallet',
                  subtitle:   'Enter your wallet PIN',
                  icon:       '💰',
                  pinLength:  4,
                  autoBiometric: true,
                  showCancel: true,
                  onCancel: () => setState(() => _tab = 0),
                  onVerify: (pin) async {
                    final ok = ref.read(walletLockProvider.notifier).verify(pin);
                    if (ok) setState(() => _walletUnlocked = true);
                    return ok;
                  },
                  onForgot: () async {
                    final confirmed = await showDialog<bool>(
                      context: ctx, builder: (_) => AlertDialog(
                        title: const Text('Forgot Wallet PIN?'),
                        content: const Text('You will be signed out. Log back in and set a new wallet PIN from Settings.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(_, false), child: const Text('Cancel')),
                          TextButton(onPressed: () => Navigator.pop(_, true),  child: const Text('Sign Out')),
                        ],
                      ),
                    );
                    if (confirmed == true) {
                      await ref.read(authServiceProvider).logout(u?.xameId ?? '');
                      ref.read(currentUserProvider.notifier).state = null;
                      if (ctx.mounted) ctx.go('/login');
                    }
                  },
                );
              }
              return XamePayScreen(
                userId:       u?.xameId ?? '',
                serverUrl:    AppConstants.serverUrl,
                xameContacts: (ref.read(contactsProvider).valueOrNull ?? [])
                    .map((c) => {'id': c.id, 'name': c.name})
                    .toList(),
              );
            }),
        ]),
        )),
      ])),
      bottomNavigationBar: _buildBottomNav(),
      floatingActionButton: _tab == 0 ? FloatingActionButton(
        onPressed:       _showAddContactDialog,
        backgroundColor: context.xPrimary,
        foregroundColor: Colors.black,
        child:           Icon(Icons.add_rounded, size: 28),
      ) : null,
    );
  }

  Widget _buildHeader(XameUser? user) => Container(
    padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
    child: Row(children: [
      GestureDetector(
        onTap: () => context.go('/profile'),
        child: XameAvatar(
          name: user?.displayName ?? '',
          profilePic: user?.profilePic,
          size: 36, isOnline: true),
      ),
      SizedBox(width: 12),
      Expanded(child: _tab == 0
        ? TextField(
            controller: _searchCtrl,
            onChanged:  (v) => setState(() => _filter = v),
            style: TextStyle(color: context.xText, fontSize: 14),
            decoration: InputDecoration(
              hintText:  'Search chats...',
              hintStyle: TextStyle(color: context.xMuted, fontSize: 14),
              prefixIcon: Icon(Icons.search, color: context.xMuted, size: 18),
              suffixIcon: _filter.isNotEmpty
                ? IconButton(
                    icon: Icon(Icons.close, color: context.xMuted, size: 18),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() => _filter = '');
                    })
                : null,
              filled: true, fillColor: context.xCard,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12, vertical: 10),
            ),
          )
        : Text((AppConstants.xamePayEnabled ? ['Chats','TV','Discover','Tel','Pay'] : ['Chats','TV','Discover','Tel'])[_tab],
            style: TextStyle(color: context.xText, fontSize: 20,
              fontWeight: FontWeight.bold)),
      ),
      _ConnectionDot(),
      _ContactRequestsBadge(),
      IconButton(
        icon: Icon(Icons.more_vert, color: context.xText),
        onPressed: _showMainMenu),
    ]),
  );

  Widget _buildBottomNav() {
    final ctx = context;
    return Container(
    padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewPadding.bottom), // NAVBAR_INSET_V1
    decoration: BoxDecoration(
      color: ctx.xSurface,
      border: Border(top: BorderSide(
        color: ctx.xMuted.withValues(alpha: 0.1)))),
    child: TabBar(
      controller: _tabCtrl,
      indicatorColor: ctx.xPrimary,
      indicatorSize: TabBarIndicatorSize.label,
      labelColor: ctx.xPrimary,
      unselectedLabelColor: ctx.xMuted,
      labelStyle: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600),
      tabs: [
        const Tab(icon: Icon(Icons.chat_bubble_outline_rounded, size: 22), text: 'Chats'),
        Tab(
          icon: Consumer(builder: (_, ref, __) {
            final contacts = ref.watch(contactsProvider).valueOrNull ?? [];
            final missed = contacts.fold<int>(0, (sum, c) => sum + c.missedCallsCount);
            if (missed <= 0) return const Icon(Icons.tv_outlined, size: 22);
            return Badge(
                  label: Text(missed > 99 ? '99+' : '$missed',
                      style: const TextStyle(fontSize: 10,
                          fontWeight: FontWeight.w700)),
                  backgroundColor: XameColors.danger,
                  child: const Icon(Icons.tv_outlined, size: 22));
          }),
          text: 'TV'),
        Tab(icon: Icon(Icons.explore_outlined,            size: 22), text: 'Discover'),
        Tab(icon: Icon(Icons.phone_outlined,              size: 22), text: 'Tel'),
        if (AppConstants.xamePayEnabled)
          Tab(icon: Icon(Icons.account_balance_wallet_outlined, size: 22), text: "Pay"),
      ],
    ),
  );
  }

  void _showAddContactDialog() {
    final ctrl = TextEditingController();
    String? error;
    Map<String, dynamic>? foundUser;
    bool searching = false;

    showModalBottomSheet(
      context: context,
      backgroundColor: context.xCard,
      isScrollControlled: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) =>
        Padding(
          padding: EdgeInsets.fromLTRB(24, 20, 24,
            MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text('Add Contact',
                style: TextStyle(color: context.xText, fontSize: 18,
                  fontWeight: FontWeight.bold)),
              Spacer(),
              IconButton(
                icon: Icon(Icons.close, color: context.xMuted),
                onPressed: () => Navigator.pop(ctx)),
            ]),
            SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: ctrl,
                  style: TextStyle(color: context.xText),
                  onSubmitted: (_) => _doSearch(
                    ctrl, setS,
                    (e) => error = e,
                    (u) => foundUser = u,
                    (s) => searching = s),
                  decoration: InputDecoration(
                    hintText:  'Enter Xame-ID',
                    hintStyle: TextStyle(color: context.xMuted),
                    prefixIcon: Icon(Icons.alternate_email,
                      color: context.xMuted, size: 20),
                    filled: true, fillColor: context.xCard,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(
                        color: XameColors.primary, width: 1.5)),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 14),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(height: 50,
                child: ElevatedButton(
                  onPressed: searching ? null : () => _doSearch(
                    ctrl, setS,
                    (e) => error = e,
                    (u) => foundUser = u,
                    (s) => searching = s),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: XameColors.primary,
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12))),
                  child: searching
                    ? const SizedBox(width: 18, height: 18,
                        child: CircularProgressIndicator(
                          color: Colors.black, strokeWidth: 2))
                    : const Text('Search'),
                )),
            ]),
            if (error != null) ...[
              SizedBox(height: 10),
              Row(children: [
                Icon(Icons.info_outline,
                  color: XameColors.danger, size: 16),
                SizedBox(width: 6),
                Text(error!,
                  style: TextStyle(
                    color: XameColors.danger, fontSize: 13)),
              ]),
            ],
            if (foundUser != null) ...[
              SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: XameColors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: XameColors.primary.withValues(alpha: 0.3))),
                child: Row(children: [
                  XameAvatar(name: _contactName(foundUser!), size: 44),
                  SizedBox(width: 12),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_contactName(foundUser!),
                        style: TextStyle(color: context.xText,
                          fontWeight: FontWeight.w600, fontSize: 15)),
                      SizedBox(height: 2),
                      Text(foundUser!['xameId']?.toString() ?? '',
                        style: TextStyle(
                          color: context.xMuted, fontSize: 12)),
                    ])),
                  ElevatedButton(
                    onPressed: () async {
                      final self = ref.read(currentUserProvider);
                      if (self == null) return;
                      final contactId =
                        foundUser!['xameId']?.toString();
                      if (contactId == null) return;
                      await ref.read(contactsProvider.notifier)
                        .addContact(self.xameId, contactId);
                      if (ctx.mounted) {
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Contact added!'),
                            backgroundColor: XameColors.accent));
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: XameColors.primary,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10))),
                    child: const Text('Add',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ]),
              ),
            ],
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
  }

  String _contactName(Map<String, dynamic> u) {
    final first = u['firstName']?.toString() ?? '';
    final last  = u['lastName']?.toString()  ?? '';
    final full  = '$first $last'.trim();
    return full.isNotEmpty ? full : (u['xameId']?.toString() ?? 'Unknown');
  }

  Future<void> _doSearch(
    TextEditingController ctrl,
    StateSetter setS,
    Function(String?) setError,
    Function(Map<String,dynamic>?) setFound,
    Function(bool) setSearching,
  ) async {
    final xameId = ctrl.text.trim();
    if (xameId.isEmpty) {
      setS(() => setError('Please enter a Xame-ID'));
      return;
    }
    setS(() { setError(null); setFound(null); setSearching(true); });
    try {
      final result = await ref.read(contactsProvider.notifier)
        .searchUser(xameId);
      setS(() {
        setSearching(false);
        if (result == null) setError('User not found');
        else setFound(result);
      });
    } catch (e) {
      setS(() { setSearching(false); setError('Network error. Try again.'); });
    }
  }

  void _showMainMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: context.xCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
        SizedBox(height: 8),
        Container(width: 36, height: 4,
          decoration: BoxDecoration(color: context.xMuted.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(2))),

        ListTile(
          leading: Icon(Icons.call_outlined, color: context.xMuted),
          title: Text('Calls',
            style: TextStyle(color: context.xText)),
          onTap: () { Navigator.pop(context); Navigator.push(context, MaterialPageRoute(builder: (_) => CallsHubScreen())); }),
        ListTile(
          leading: Icon(Icons.campaign_outlined, color: context.xMuted),
          title: Text("Mass Messaging",
            style: TextStyle(color: context.xText)),
          onTap: () {
            Navigator.pop(context);
            final user = ref.read(currentUserProvider);
            final socket = ref.read(socketServiceProvider);
            if (user == null) return;
            final svc = BroadcastService(socket, user.xameId);
            svc.load().then((_) => BroadcastScreen.show(context,
              service: svc,
              contacts: (ref.read(contactsProvider).value ?? []).map((c) => {"id": c.id, "name": c.name}).toList(),
              currentUserId: user.xameId,
            ));
          }),
        ListTile(
          leading: Icon(Icons.group_outlined, color: context.xMuted),
          title: Text("Groups",
            style: TextStyle(color: context.xText)),
          onTap: () {
            Navigator.pop(context);
            final user = ref.read(currentUserProvider);
            final socket = ref.read(socketServiceProvider);
            if (user == null) return;
            final svc = ref.read(groupsServiceProvider) ?? GroupsService(socket, user.xameId);
            GroupsListScreen.show(context,
              service: svc,
              contacts: (ref.read(contactsProvider).value ?? []).map((c) => {"id": c.id, "name": c.name}).toList(),
              currentUserId: user.xameId,
              onOpenChat: (group) {
                Navigator.pop(context);
                Navigator.push(context, MaterialPageRoute(
                  builder: (_) => GroupChatScreen(
                    group: group,
                    currentUserId: user.xameId,
                    service: svc,
                  ),
                ));
              },
            );
          }),
        ListTile(
          leading: Icon(Icons.card_giftcard_outlined, color: context.xMuted),
          title: Text('Invite Friends',
            style: TextStyle(color: context.xText)),
          onTap: () {
            Navigator.pop(context);
            final user = ref.read(currentUserProvider);
            if (user == null) return;
            showModalBottomSheet(
              context: context,
              backgroundColor: Colors.transparent,
              builder: (_) => _InviteSheet(user: user),
            );
          }),
        ListTile(
          leading: Icon(Icons.workspaces_outlined, color: context.xMuted),
          title: Text('Spaces',
            style: TextStyle(color: context.xText)),
          onTap: () { Navigator.pop(context); context.go('/spaces'); }),
        ListTile(
          leading: Icon(Icons.schedule_outlined, color: context.xMuted),
          title: Text('Message Schedule',
            style: TextStyle(color: context.xText)),
          onTap: () {
            Navigator.pop(context);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const MessageScheduleScreen()));
          }),
        ListTile(
          leading: Icon(Icons.public_rounded, color: context.xMuted),
          title: Text('Public Web Profile',
            style: TextStyle(color: context.xText)),
          onTap: () {
            Navigator.pop(context);
            context.go('/public-web-profile');
          }),
        ListTile(
          leading: Icon(Icons.settings_outlined, color: context.xMuted),
          title: Text('Settings',
            style: TextStyle(color: context.xText)),
          onTap: () { Navigator.pop(context); context.go('/settings'); }),
        ListTile(
          leading: const Icon(Icons.logout_rounded, color: XameColors.danger),
          title: Text('Sign Out',
            style: TextStyle(color: XameColors.danger)),
          onTap: () { Navigator.pop(context); _signOut(); }),
        SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _signOut() async {
    final user = ref.read(currentUserProvider);
    if (user != null) {
      await ref.read(authServiceProvider).logout(user.xameId);
      ref.read(socketServiceProvider).disconnect();
    }
    // Clear all local cache so next user sees no previous data
    await CacheService.clearAll();
    ref.read(currentUserProvider.notifier).state = null;
    if (mounted) context.go('/login');
  }
}

// ── Connection dot ─────────────────────────────────────────────────────────
class _ConnectionDot extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(socketStateProvider).valueOrNull;
    final connected = state == SocketState.connected;
    return Container(
      width: 8, height: 8, margin: const EdgeInsets.only(right: 4),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: connected ? context.xAccent : Colors.orange),
    );
  }
}

// ── Chats Tab ──────────────────────────────────────────────────────────────
class _ChatsTab extends ConsumerWidget {
  final String filter;
  _ChatsTab({required this.filter});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final contacts = ref.watch(contactsProvider);
    final self     = ref.watch(currentUserProvider);

    return contacts.when(
      loading: () {
        final cached = contacts.valueOrNull;
        if (cached != null && cached.isNotEmpty) {
          // Cache already loaded — skip spinner and render directly
          return _buildChatList(context, ref, cached, filter, self);
        }
        return Center(
          child: CircularProgressIndicator(color: context.xPrimary));
      },
      error: (e, _) => Center(
        child: Text('Error: $e',
          style: TextStyle(color: context.xMuted))),
      data: (list) => _buildChatList(context, ref, list, filter, self),
    );
  }

  Widget _buildChatList(BuildContext context, WidgetRef ref,
      List<ContactModel> list, String filter, XameUser? self) {
        var filtered = list.where((c) =>
          filter.isEmpty ||
          c.name.toLowerCase().contains(filter.toLowerCase()) ||
          c.id.toLowerCase().contains(filter.toLowerCase())
        ).toList();

        filtered.sort((a, b) =>
          b.lastInteractionTs.compareTo(a.lastInteractionTs));

        final selfList = filtered.where((c) => c.id == self?.xameId).toList();
        final others   = filtered.where((c) => c.id != self?.xameId).toList();

        // GROUPS_APP_V1: groups live in the Chats list too
        ref.watch(groupsVersionProvider);
        final groupsSvc = ref.watch(groupsServiceProvider);
        final groupRows = (groupsSvc?.groups ?? <XameGroup>[]).where((g) =>
            filter.isEmpty || g.name.toLowerCase().contains(filter.toLowerCase())).toList();
        groupRows.sort((a, b) => (b.lastMessageTs ?? 0).compareTo(a.lastMessageTs ?? 0));
        if (list.isEmpty && groupRows.isEmpty) {
          return _EmptyChats();
        }

        final items = <Widget>[
          ...selfList.map((c) => _ContactTile(contact: c, isSelf: true)),
          if (groupRows.isNotEmpty && groupsSvc != null) _GroupsHeader(groupRows.length),
          if (groupsSvc != null)
            ...groupRows.map((g) => _GroupTile(group: g, svc: groupsSvc, selfId: self?.xameId ?? '')),
          if (others.isNotEmpty) _SectionHeader(others.length),
          ...others.map((c) => _ContactTile(contact: c)),
        ];

        return ListView.builder(
          padding: const EdgeInsets.only(bottom: 80),
          itemCount: items.length,
          itemBuilder: (_, i) => items[i],
        );
  }
}

// ── Groups in the Chats list (GROUPS_APP_V1) ─────────────────────────────────
final groupsVersionProvider = StateProvider<int>((ref) => 0);

final groupsServiceProvider = Provider<GroupsService?>((ref) {
  final userId = ref.watch(currentUserProvider.select((u) => u?.xameId));
  if (userId == null) return null;
  final svc = GroupsService(ref.read(socketServiceProvider), userId);
  var disposed = false;
  void bump() {
    if (!disposed) ref.read(groupsVersionProvider.notifier).state++;
  }
  svc.onGroupsChanged = bump;
  // GROUPS_ADMIN_V1: lets the chat's group-info panel offer your contacts when adding members
  svc.contactsLoader = () => (ref.read(contactsProvider).value ?? [])
      .map<Map<String, dynamic>>((c) => {"id": c.id, "name": c.name}).toList();
  svc.loadGroups().then((_) => bump());
  ref.onDispose(() {
    disposed = true;
    svc.dispose();
  });
  return svc;
});

class _GroupsHeader extends StatelessWidget {
  final int count;
  const _GroupsHeader(this.count);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
    child: Row(children: [
      Text('Groups',
        style: TextStyle(color: context.xMuted, fontSize: 12,
            fontWeight: FontWeight.w600, letterSpacing: 0.5)),
      const SizedBox(width: 8),
      Text('$count',
        style: TextStyle(color: context.xMuted.withValues(alpha: 0.5), fontSize: 12)),
    ]),
  );
}

class _GroupTile extends StatelessWidget {
  final XameGroup group;
  final GroupsService svc;
  final String selfId;
  const _GroupTile({required this.group, required this.svc, required this.selfId});

  String _subtitle() {
    final preview = group.lastMessagePreview ?? '';
    if (preview.isNotEmpty) return preview;
    final mine = group.members.where((m) => m.userId == selfId).toList();
    final by = mine.isNotEmpty ? (mine.first.addedBy ?? '') : '';
    if (by.isNotEmpty && by != selfId) {
      final adder = group.members.where((m) => m.userId == by).toList();
      final who = (adder.isNotEmpty && adder.first.name.isNotEmpty) ? adder.first.name : by;
      return 'Added by $who';
    }
    return 'No messages yet';
  }

  String _when() {
    final ts = group.lastMessageTs ?? 0;
    if (ts <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ts).toLocal();
    final now = DateTime.now();
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    }
    return '${dt.day}/${dt.month}';
  }

  @override
  Widget build(BuildContext context) {
    final when = _when();
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.push(context, MaterialPageRoute(
        builder: (_) => GroupChatScreen(group: group, currentUserId: selfId, service: svc))),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: context.xPrimary.withValues(alpha: 0.15),
            child: Icon(Icons.group, color: context.xPrimary)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(group.name, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.xText, fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(_subtitle(), maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.xMuted, fontSize: 13)),
          ])),
          if (when.isNotEmpty)
            Text(when, style: TextStyle(color: context.xMuted, fontSize: 12)),
        ]),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final int count;
  _SectionHeader(this.count);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
    child: Row(children: [
      Text('All Contacts',
        style: TextStyle(color: context.xMuted, fontSize: 12,
          fontWeight: FontWeight.w600, letterSpacing: 0.5)),
      SizedBox(width: 8),
      Text('$count',
        style: TextStyle(color: context.xMuted.withValues(alpha: 0.5), fontSize: 12)),
    ]),
  );
}

class _EmptyChats extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Center(
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Container(width: 80, height: 80,
        decoration: BoxDecoration(
          color: XameColors.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(24)),
        child: Icon(Icons.chat_bubble_outline_rounded,
          color: XameColors.primary, size: 36)),
      SizedBox(height: 20),
      Text('XamePage',
        style: TextStyle(color: XameColors.primary, fontSize: 28,
          fontWeight: FontWeight.w900, letterSpacing: 1)),
      SizedBox(height: 4),
      Text('created by Gibson Agbor',
        style: TextStyle(color: context.xMuted, fontSize: 12)),
      SizedBox(height: 16),
      Text('Tap + to add a contact and start chatting',
        style: TextStyle(color: context.xMuted, fontSize: 14),
        textAlign: TextAlign.center),
    ]),
  );
}

// ── Contact Tile ───────────────────────────────────────────────────────────
class _ContactTile extends ConsumerWidget {
  final ContactModel contact;
  final bool isSelf;
  _ContactTile({required this.contact, this.isSelf = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isTyping = ref.watch(typingProvider).contains(contact.id);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => context.go('/chat/${contact.id}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(children: [
          Stack(children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () async {
                if (contact.hasNewDiscoveryPost) {
                  ref.read(contactsProvider.notifier).clearDiscoveryDot(contact.id);
                  ref.read(socketServiceProvider).emitMarkDiscoverySeen(contact.id);
                }
                final currentUserId = ref.read(currentUserProvider)?.xameId ?? '';
                if (contact.id == currentUserId) {
                  showCreateStorySheet(context, currentUserId);
                  return;
                }
                final allStories = await DiscoveryApiService.fetchStories(currentUserId);
                final contactStories = allStories.where((s) =>
                    (s['authorId'] as String? ?? '') == contact.id).toList();
                if (contactStories.isNotEmpty) {
                  final contactIds = (ref.read(contactsProvider).valueOrNull ?? [])
                      .map((c) => c.id).toSet();
                  final others = allStories.where((s) {
                    final a = s['authorId'] as String? ?? '';
                    return a != contact.id && a != currentUserId && contactIds.contains(a);
                  }).toList();
                  bool seenGroup(Map<String, dynamic> g) => g['hasSeen'] as bool? ?? false;
                  final groups = [
                    ...contactStories,
                    ...others.where((g) => !seenGroup(g)),
                    ...others.where(seenGroup),
                  ].map((s) => StoryGroup.fromMap(s)).toList();
                  Navigator.of(context).push(PageRouteBuilder(
                    pageBuilder: (_, anim, __) => FadeTransition(
                      opacity: anim,
                      child: StoryViewerScreen(
                        groups: groups,
                        initialGroupIndex: 0,
                        currentUserId: currentUserId,
                      ),
                    ),
                    transitionDuration: const Duration(milliseconds: 200),
                    reverseTransitionDuration: const Duration(milliseconds: 200),
                  ));
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text('${contact.name} has no active stories right now'),
                    duration: const Duration(seconds: 2),
                  ));
                }
              },
              child: XameAvatar(
                name: contact.name,
                profilePic: contact.isProfilePicHidden
                  ? null : contact.profilePic,
                size: 50, isOnline: contact.isOnline,
                hasNewDiscoveryPost: contact.hasNewDiscoveryPost,
              ),
            ),
            if (contact.unreadCount > 0)
              Positioned(right: 0, top: 0,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: context.xPrimary, shape: BoxShape.circle),
                  child: Text(
                    contact.unreadCount > 99
                      ? '99+' : '${contact.unreadCount}',
                    style: TextStyle(color: Colors.black,
                      fontSize: 9, fontWeight: FontWeight.bold)),
                )),
          ]),
          const SizedBox(width: 12),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(child: Row(children: [
                  Flexible(child: Text(contact.name,
                    style: TextStyle(color: context.xText, fontSize: 15,
                      fontWeight: contact.unreadCount > 0
                        ? FontWeight.w700 : FontWeight.w500),
                    maxLines: 1, overflow: TextOverflow.ellipsis)),
                  if ((contact.personalStatusEmoji ?? '').isNotEmpty) ...[
                    const SizedBox(width: 5),
                    Text(contact.personalStatusEmoji!,
                      style: const TextStyle(fontSize: 13)),
                  ],
                ])),
                if (contact.lastInteractionTs > 0)
                  Text(_fmtTime(contact.lastInteractionTs),
                    style: TextStyle(
                      color: contact.unreadCount > 0
                        ? context.xPrimary : context.xMuted.withValues(alpha: 0.3),
                      fontSize: 11)),
              ]),
              const SizedBox(height: 3),
              Text(
                isTyping ? 'typing...'
                  : contact.lastInteractionPreview.isNotEmpty
                    ? contact.lastInteractionPreview
                    : (contact.personalStatusMessage ?? '').isNotEmpty
                      ? contact.personalStatusMessage!
                      : "Hey there I'm on XamePage",
                style: TextStyle(
                  color: isTyping ? context.xAccent : context.xMuted,
                  fontSize: 13,
                  fontStyle: isTyping
                    ? FontStyle.italic : FontStyle.normal),
                maxLines: 1, overflow: TextOverflow.ellipsis,
              ),
            ],
          )),
        ]),
      ),
    );
  }

  String _fmtTime(int ts) {
    final dt   = DateTime.fromMillisecondsSinceEpoch(ts);
    final now  = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inDays == 0)
      return '${dt.hour.toString().padLeft(2,'0')}:'
             '${dt.minute.toString().padLeft(2,'0')}';
    if (diff.inDays == 1) return 'Yesterday';
    if (diff.inDays < 7)
      return ['Sun','Mon','Tue','Wed','Thu','Fri','Sat'][dt.weekday % 7];
    return '${dt.day}/${dt.month}/${dt.year.toString().substring(2)}';
  }
}

// ── Shared Avatar widget ───────────────────────────────────────────────────
class XameAvatar extends StatelessWidget {
  final String  name;
  final String? profilePic;
  final double  size;
  final bool    isOnline;
  final bool    hasNewDiscoveryPost;
  const XameAvatar({
    super.key, required this.name,
    this.profilePic, this.size = 44, this.isOnline = false,
    this.hasNewDiscoveryPost = false,  });

  String get _initials {
    final parts = name.trim().split(' ')
      .where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts[0][0].toUpperCase();
    return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none, children: [
    Container(
      width: size, height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: isOnline
          ? Border.all(color: XameColors.primary, width: 2)
          : null),
      child: ClipOval(
        child: profilePic != null && profilePic!.isNotEmpty
          ? CachedNetworkImage(
              imageUrl: profilePic!, fit: BoxFit.cover,
              memCacheWidth: (size * 4).round(),
              placeholder: (_, __) => _Initials(_initials, size),
              errorWidget: (_, __, ___) => _Initials(_initials, size))
          : _Initials(_initials, size),
      ),
    ),
    if (hasNewDiscoveryPost)
      Positioned(right: 0, bottom: 0,
        child: Container(
          width: size * 0.26, height: size * 0.26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: XameColors.accent,
            border: Border.all(color: XameColors.darkBg, width: 1.5)),
        )),
  ]);
}

class _Initials extends StatelessWidget {
  final String text; final double size;
  _Initials(this.text, this.size);
  @override
  Widget build(BuildContext context) => Container(
    width: size, height: size, color: context.xCard,
    child: Center(child: Text(text,
      style: TextStyle(color: XameColors.primary,
        fontSize: size * 0.35, fontWeight: FontWeight.bold))),
  );
}

class _PlaceholderTab extends StatelessWidget {
  final String label; final IconData icon;
  _PlaceholderTab(this.label, this.icon);
  @override
  Widget build(BuildContext context) => Center(
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Icon(icon, color: XameColors.darkSurface.withValues(alpha: 0.5), size: 48),
      SizedBox(height: 12),
      Text(label, style: TextStyle(color: XameColors.darkSurface, fontSize: 16)),
      SizedBox(height: 4),
      Text('Coming soon',
        style: TextStyle(color: context.xMuted.withValues(alpha: 0.5), fontSize: 12)),
    ]),
  );
}


class _ChatPinPrompt extends ConsumerStatefulWidget {
  final String contactId;
  final VoidCallback onUnlocked;
  const _ChatPinPrompt({required this.contactId, required this.onUnlocked});
  @override
  ConsumerState<_ChatPinPrompt> createState() => _ChatPinPromptState();
}

class _ChatPinPromptState extends ConsumerState<_ChatPinPrompt> {
  String _pin   = '';
  String _error = '';

  void _onKey(String val) {
    if (val == '⌫') {
      setState(() { _pin = _pin.isEmpty ? '' : _pin.substring(0, _pin.length-1); _error = ''; });
    } else if (_pin.length < 4) {
      final next = _pin + val;
      setState(() => _pin = next);
      if (next.length == 4) {
        Future.delayed(const Duration(milliseconds: 100), () => _verify(next));
      }
    }
  }

  void _verify(String pin) {
    final ok = ref.read(chatLockProvider.notifier).verify(widget.contactId, pin);
    if (ok) {
      Navigator.pop(context);
      widget.onUnlocked();
    } else {
      setState(() { _pin = ''; _error = 'Incorrect PIN. Try again.'; });
    }
  }

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.all(16),
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: context.xCard,
      borderRadius: BorderRadius.circular(24)),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Text('🔒', style: TextStyle(fontSize: 40)),
      const SizedBox(height: 12),
      Text('Chat Locked', style: TextStyle(color: context.xText,
          fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text('Enter PIN to open', style: TextStyle(color: context.xMuted, fontSize: 13)),
      const SizedBox(height: 20),
      Row(mainAxisAlignment: MainAxisAlignment.center,
        children: List.generate(4, (i) => Container(
          margin: const EdgeInsets.symmetric(horizontal: 8),
          width: 14, height: 14,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: i < _pin.length
              ? context.xPrimary
              : context.xMuted.withValues(alpha: 0.3))))),
      const SizedBox(height: 12),
      if (_error.isNotEmpty)
        Text(_error, style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
      const SizedBox(height: 16),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: GridView.count(
          crossAxisCount: 3, shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10, crossAxisSpacing: 10,
          children: [
            ...[1,2,3,4,5,6,7,8,9].map((n) => GestureDetector(
              onTap: () => _onKey(n.toString()),
              child: Container(
                decoration: BoxDecoration(
                  color: context.xSurface,
                  borderRadius: BorderRadius.circular(12)),
                child: Center(child: Text(n.toString(),
                  style: TextStyle(color: context.xText,
                      fontSize: 22, fontWeight: FontWeight.w600)))))),
            const SizedBox(),
            GestureDetector(
              onTap: () => _onKey('0'),
              child: Container(
                decoration: BoxDecoration(
                  color: context.xSurface,
                  borderRadius: BorderRadius.circular(12)),
                child: Center(child: Text('0',
                  style: TextStyle(color: context.xText,
                      fontSize: 22, fontWeight: FontWeight.w600))))),
            GestureDetector(
              onTap: () => _onKey('⌫'),
              child: Container(
                decoration: BoxDecoration(
                  color: context.xSurface,
                  borderRadius: BorderRadius.circular(12)),
                child: Center(child: Text('⌫',
                  style: TextStyle(color: context.xText, fontSize: 20))))),
          ],
        ),
      ),
      const SizedBox(height: 12),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text('Cancel', style: TextStyle(color: context.xMuted))),
    ]),
  );
}

// ── Contact Requests Badge ────────────────────────────────────────────────────
class _ContactRequestsBadge extends ConsumerStatefulWidget {
  @override
  ConsumerState<_ContactRequestsBadge> createState() => _ContactRequestsBadgeState();
}

class _ContactRequestsBadgeState extends ConsumerState<_ContactRequestsBadge> {
  int _count = 0;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _fetchCount();
    _sub = ref.read(socketServiceProvider).contactRequest.listen((_) {
      if (mounted) setState(() => _count++);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _fetchCount() async {
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    try {
      final dio = Dio(BaseOptions(baseUrl: AppConstants.serverUrl));
      final res = await dio.get('/api/add-requests/${user.xameId}');
      final data = res.data as Map<String, dynamic>;
      if (data['success'] == true && mounted) {
        setState(() => _count = (data['requests'] as List).length);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Stack(clipBehavior: Clip.none, children: [
      IconButton(
        icon: Icon(Icons.person_add_outlined, color: context.xText),
        onPressed: () async {
          await context.push('/contact-requests');
          _fetchCount();
        }),
      if (_count > 0)
        Positioned(top: 6, right: 6,
          child: Container(
            width: 16, height: 16,
            decoration: BoxDecoration(
              color: context.xAccent,
              shape: BoxShape.circle),
            child: Center(child: Text('$_count',
              style: const TextStyle(color: Colors.black,
                  fontSize: 9, fontWeight: FontWeight.w800))))),
    ]);
  }
}

// ── Invite Friends Sheet ──────────────────────────────────────────────────────
class _InviteSheet extends StatefulWidget {
  final dynamic user;
  const _InviteSheet({required this.user});
  @override
  State<_InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends State<_InviteSheet> {
  String _code = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _fetchCode();
  }

  Future<void> _fetchCode() async {
    try {
      final r = await http.get(Uri.parse(AppConstants.serverUrl + '/api/rewards/' + widget.user.xameId));
      final d = jsonDecode(r.body);
      if (mounted) setState(() {
        _code = (d['account']?['referralCode'] as String?) ?? (widget.user.xameId as String?) ?? '';
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() {
        _code = (widget.user.xameId as String?) ?? '';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    final link = 'https://app.xamepage.com/join/$code';
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF13131A),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(color: Colors.white.withOpacity(0.08)),
      ),
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 40, height: 4, decoration: BoxDecoration(
          color: Colors.white24, borderRadius: BorderRadius.circular(2))),
        const SizedBox(height: 20),
        Row(children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF00E5FF), Color(0xFF7C4DFF)]),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.card_giftcard_rounded, color: Colors.white, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Invite Friends', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
            const Text('Earn XameCoins for every signup', style: TextStyle(color: Colors.white54, fontSize: 13)),
          ])),
          IconButton(icon: const Icon(Icons.close, color: Colors.white38), onPressed: () => Navigator.pop(context)),
        ]),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.05),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white.withOpacity(0.08)),
          ),
          child: Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Your referral code', style: TextStyle(color: Colors.white38, fontSize: 11)),
              const SizedBox(height: 4),
              _loading ? const SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF00E5FF))) : Text(code, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: 1.2)),
            ])),
            IconButton(
              icon: const Icon(Icons.copy_rounded, color: Color(0xFF00E5FF), size: 20),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Referral code copied!'), behavior: SnackBarBehavior.floating));
              },
            ),
          ]),
        ),
        const SizedBox(height: 12),
        SizedBox(width: double.infinity,
          child: ElevatedButton.icon(
            icon: const Icon(Icons.share_rounded),
            label: const Text('Share Invite Link'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF00E5FF),
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            onPressed: () {
              Share.share('Join me on XamePage and earn XameCoins together!\nDownload ⬇️ https://app.xamepage.com/join/$code');
            },
          ),
        ),
      ]),
    );
  }
}

