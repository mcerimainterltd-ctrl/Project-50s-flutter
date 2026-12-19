// lib/screens/phone_screen.dart
// XamePage Phone — Tabs: Recents | Contacts | Keypad
// Real country flags, live credits from API, native device contacts

import 'dart:convert';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_tts/flutter_tts.dart'; // XAMETEL_CALL_OPTIONS_V1
import '../features/xametel/screens/xametel_numbers_screen.dart';
import 'package:xamepage/core/theme/app_theme.dart';
import 'package:xamepage/core/services/cache_service.dart';
import '../core/services/auth_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:xamepage/features/xametel/screens/xametel_outgoing_call_screen.dart';

// XAMETEL_AUTH_HEADERS_V1: session token for call-credits requests
Future<Map<String, String>> _xmAuthHeaders({bool json = false}) async {
  final tok = await const FlutterSecureStorage().read(key: 'xame:sessionToken');
  return {
    if (json) 'Content-Type': 'application/json',
    if (tok != null && tok.isNotEmpty) 'Authorization': 'Bearer $tok',
  };
}

// ── Colours ───────────────────────────────────────────────────────────────────

// ── Models ────────────────────────────────────────────────────────────────────
String? _xameInviteCode;

class _InviteButton extends StatefulWidget {
  final String number;
  const _InviteButton({required this.number});
  @override
  State<_InviteButton> createState() => _InviteButtonState();
}

class _InviteButtonState extends State<_InviteButton> {
  static const _prefsKey = 'xame_invites_v1';
  static const _maxInvites = 3;
  static const _cooldown = Duration(days: 3);
  int _count = 0;
  DateTime? _last;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Map<String, dynamic>> _readAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  Future<void> _load() async {
    final all = await _readAll();
    final e = all[widget.number];
    if (e is Map && mounted) {
      setState(() {
        _count = (e['n'] as num?)?.toInt() ?? 0;
        final t = (e['t'] as num?)?.toInt();
        _last = t == null ? null : DateTime.fromMillisecondsSinceEpoch(t);
      });
    }
  }

  Future<void> _invite() async {
    final code = _xameInviteCode ?? '';
    final link = code.isEmpty
        ? 'https://app.xamepage.com'
        : 'https://app.xamepage.com/join/$code';
    final text = _count == 0
        ? 'Join me on XamePage and earn XameCoins together!\nDownload $link'
        : 'Still waiting for you on XamePage! Join me here: $link';
    final sep = Theme.of(context).platform == TargetPlatform.iOS ? '&' : '?';
    final number = widget.number.replaceAll(RegExp(r'[^0-9+]'), '');
    final uri = Uri.parse('sms:$number${sep}body=${Uri.encodeComponent(text)}');
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!mounted) return;
    if (!opened) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the messaging app')));
      return;
    }
    final all = await _readAll();
    final now = DateTime.now();
    all[widget.number] = {'n': _count + 1, 't': now.millisecondsSinceEpoch};
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(all));
    if (mounted) setState(() { _count += 1; _last = now; });
  }

  @override
  Widget build(BuildContext context) {
    if (_count >= _maxInvites) {
      return const Padding(
        padding: EdgeInsets.only(right: 8),
        child: Text('Invited 3 times',
            style: TextStyle(color: Colors.white38, fontSize: 11)));
    }
    if (_last != null) {
      final left = _last!.add(_cooldown).difference(DateTime.now());
      if (left > Duration.zero) {
        final days = (left.inHours / 24).ceil();
        return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Text('Invite opened - again in ${days}d',
              style: const TextStyle(color: Colors.white38, fontSize: 11)));
      }
    }
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: _invite,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: XameColors.accent.withOpacity(0.1),
            border: Border.all(color: XameColors.accent.withOpacity(0.4))),
          child: Text(_count == 0 ? 'Invite' : 'Remind',
              style: TextStyle(
                  color: XameColors.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w600)))));
  }
}

class _DevContact {
  final String name;
  final List<String> phones;
  bool isOnXame;
  _DevContact({required this.name, required this.phones, this.isOnXame = false});
  String get primary => phones.isNotEmpty ? phones.first : '';
  String get initials {
    final p = name.trim().split(' ').where((s) => s.isNotEmpty).toList();
    if (p.length >= 2) return '${p[0][0]}${p[1][0]}'.toUpperCase();
    return name.isNotEmpty ? name[0].toUpperCase() : '?';
  }
}

class _CallRecord {
  final String callerId, recipientId, status;
  final String? startTime, callType;
  final int? duration;
  _CallRecord.fromJson(Map<String, dynamic> j)
      : callerId    = j['callerId']    ?? '',
        recipientId = j['recipientId'] ?? '',
        status      = j['status']      ?? '',
        startTime   = j['startTime'],
        callType    = j['callType'],
        duration    = (j['duration'] as num?)?.toInt();
}

class _Country {
  final String code, dial, flag, name, currency;
  final double fxRate; // rate vs NGN
  const _Country({
    required this.code,
    required this.dial,
    required this.flag,
    required this.name,
    this.currency = 'NGN',
    this.fxRate   = 1.0,
  });
}

// ── Real country flags using Unicode Regional Indicator pairs ─────────────────
String _flag(String code) {
  if (code.length != 2) return '🌐';
  final base = 0x1F1E6 - 0x41;
  return String.fromCharCode(base + code.codeUnitAt(0)) +
         String.fromCharCode(base + code.codeUnitAt(1));
}

// ── Country data (populated dynamically from API) ────────────────────────────
final _kCountries = [
  _Country(code:'NG', dial:'+234', flag:_flag('NG'), name:'Nigeria'),
  _Country(code:'US', dial:'+1',   flag:_flag('US'), name:'United States'),
  _Country(code:'GB', dial:'+44',  flag:_flag('GB'), name:'United Kingdom'),
  _Country(code:'GH', dial:'+233', flag:_flag('GH'), name:'Ghana'),
  _Country(code:'KE', dial:'+254', flag:_flag('KE'), name:'Kenya'),
  _Country(code:'ZA', dial:'+27',  flag:_flag('ZA'), name:'South Africa'),
  _Country(code:'CM', dial:'+237', flag:_flag('CM'), name:'Cameroon'),
  _Country(code:'SN', dial:'+221', flag:_flag('SN'), name:'Senegal'),
  _Country(code:'CI', dial:'+225', flag:_flag('CI'), name:'Côte d\'Ivoire'),
  _Country(code:'FR', dial:'+33',  flag:_flag('FR'), name:'France'),
  _Country(code:'DE', dial:'+49',  flag:_flag('DE'), name:'Germany'),
  _Country(code:'CA', dial:'+1',   flag:_flag('CA'), name:'Canada'),
  _Country(code:'AU', dial:'+61',  flag:_flag('AU'), name:'Australia'),
  _Country(code:'IN', dial:'+91',  flag:_flag('IN'), name:'India'),
  _Country(code:'AE', dial:'+971', flag:_flag('AE'), name:'UAE'),
  _Country(code:'BR', dial:'+55',  flag:_flag('BR'), name:'Brazil'),
  _Country(code:'PH', dial:'+63',  flag:_flag('PH'), name:'Philippines'),
  _Country(code:'ZM', dial:'+260', flag:_flag('ZM'), name:'Zambia'),
  _Country(code:'UG', dial:'+256', flag:_flag('UG'), name:'Uganda'),
  _Country(code:'TZ', dial:'+255', flag:_flag('TZ'), name:'Tanzania'),
  _Country(code:'RW', dial:'+250', flag:_flag('RW'), name:'Rwanda'),
  _Country(code:'EG', dial:'+20',  flag:_flag('EG'), name:'Egypt'),
  _Country(code:'SA', dial:'+966', flag:_flag('SA'), name:'Saudi Arabia'),
  _Country(code:'JP', dial:'+81',  flag:_flag('JP'), name:'Japan'),
  _Country(code:'SG', dial:'+65',  flag:_flag('SG'), name:'Singapore'),
  _Country(code:'MY', dial:'+60',  flag:_flag('MY'), name:'Malaysia'),
  _Country(code:'ZW', dial:'+263', flag:_flag('ZW'), name:'Zimbabwe'),
  _Country(code:'ET', dial:'+251', flag:_flag('ET'), name:'Ethiopia'),
  _Country(code:'MX', dial:'+52',  flag:_flag('MX'), name:'Mexico'),
  _Country(code:'TR', dial:'+90',  flag:_flag('TR'), name:'Turkey'),
  _Country(code:'PK', dial:'+92',  flag:_flag('PK'), name:'Pakistan'),
  _Country(code:'ID', dial:'+62',  flag:_flag('ID'), name:'Indonesia'),
  _Country(code:'QA', dial:'+974', flag:_flag('QA'), name:'Qatar'),
  _Country(code:'KW', dial:'+965', flag:_flag('KW'), name:'Kuwait'),
  _Country(code:'IT', dial:'+39',  flag:_flag('IT'), name:'Italy'),
  _Country(code:'ES', dial:'+34',  flag:_flag('ES'), name:'Spain'),
  _Country(code:'NL', dial:'+31',  flag:_flag('NL'), name:'Netherlands'),
  _Country(code:'SE', dial:'+46',  flag:_flag('SE'), name:'Sweden'),
  _Country(code:'NO', dial:'+47',  flag:_flag('NO'), name:'Norway'),
  _Country(code:'CH', dial:'+41',  flag:_flag('CH'), name:'Switzerland'),
];

// ── Screen ────────────────────────────────────────────────────────────────────
// Lightweight XamePage contact model (avoids circular import from contacts_provider)
class XameContact {
  final String id, name;
  final String? profilePic;
  const XameContact({required this.id, required this.name, this.profilePic});
}

class PhoneScreen extends StatefulWidget {
  final String userId, serverUrl;
  final List<XameContact> xameContacts;
  const PhoneScreen({
    super.key,
    required this.userId,
    required this.serverUrl,
    this.xameContacts = const [],
  });
  @override State<PhoneScreen> createState() => _PhoneScreenState();
}

class _PhoneScreenState extends State<PhoneScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tab;

  // Credits
  double _credits     = 0;
  String _creditsCurr = 'NGN';
  bool _creditsHidden = true;
  Map<String, dynamic> _rates = {};
  Map<String, dynamic> _sipRates = {}; // XAMETEL_SIP_PRICE_UI_V1
  String _sipBlock = ''; // XAMETEL_SIP_BLOCK_UI_V1
  Map<String, dynamic> _xtCfg = {}; // XAMETEL_CALL_OPTIONS_V1
  String _xtRoute = 'phone';
  String _xtCallerId = 'general';
  bool _xtOptsOpen = false;

  // Recents
  List<_CallRecord> _recents = [];
  bool _recentsLoading = false;

  // Contacts
  List<_DevContact> _contacts      = [];
  bool _contactsLoaded   = false;
  bool _contactsLoading  = false;
  String _q = '';

  // Keypad
  final TextEditingController _dialCtrl = TextEditingController(); // DIAL_EDIT_V1
  String get _dial => _dialCtrl.text;

  void _dialInsert(String d) {
    final t = _dialCtrl.text;
    final sel = _dialCtrl.selection;
    final s = sel.isValid ? sel.start : t.length;
    final e = sel.isValid ? sel.end : t.length;
    if (d == '+' && (s != 0 || t.startsWith('+'))) return;
    _dialCtrl.value = TextEditingValue(
      text: t.replaceRange(s, e, d),
      selection: TextSelection.collapsed(offset: s + d.length),
    );
    setState(() {});
  }

  void _dialBackspace() {
    final t = _dialCtrl.text;
    if (t.isEmpty) return;
    final sel = _dialCtrl.selection;
    final s = sel.isValid ? sel.start : t.length;
    final e = sel.isValid ? sel.end : t.length;
    if (s == e && s == 0) return;
    final from = s == e ? s - 1 : s;
    _dialCtrl.value = TextEditingValue(
      text: t.replaceRange(from, e, ''),
      selection: TextSelection.collapsed(offset: from),
    );
    setState(() {});
  }
  List<_Country> _countries = _kCountries;
  _Country _country = _kCountries.first;
  Map<String, double> _fxRates = {}; // currency -> NGN rate

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 3, vsync: this, initialIndex: 1)
      ..addListener(() {
        if (_tab.index == 0 && _recents.isEmpty) _loadRecents();
        if (_tab.index == 1 && !_contactsLoaded) _loadContacts();
      });
    // Load cached recents instantly
    final cachedRecents = CacheService.loadPhoneRecents();
    if (cachedRecents.isNotEmpty) {
      _recents = cachedRecents.map((r) => _CallRecord.fromJson(r)).toList();
    }
    // Load cached device contacts instantly before permission request
    final cachedContacts = CacheService.loadDevContacts();
    if (cachedContacts.isNotEmpty) {
      _contacts = cachedContacts.map((m) => _DevContact(
        name:   m['name']   as String? ?? '',
        phones: List<String>.from(m['phones'] as List? ?? []),
      )).toList();
      _contactsLoaded = true;
    }
    _loadCredits();
    _loadRates();
    _loadCountries();
    _loadFxRates();
    _loadCreditsVisibility();
    _loadRecents();
    _loadContacts(); // Refresh from device in background
    _fetchInviteCode();
  }

  @override
  void dispose() { _tab.dispose(); super.dispose(); }

  // ── API ─────────────────────────────────────────────────────────────────────

  Future<void> _loadCreditsVisibility() async {
    final p = await SharedPreferences.getInstance();
    if (mounted) setState(() => _creditsHidden = p.getBool('phone:creditsHidden') ?? true);
  }

  Future<void> _loadCredits() async {
    try {
      final r = await http.get(Uri.parse(
          '${widget.serverUrl}/api/call-credits/${widget.userId}'), headers: await _xmAuthHeaders())
          .timeout(const Duration(seconds: 8));
      final d = jsonDecode(r.body);
      if (d['success'] == true && mounted) setState(() {
        _credits     = (d['balance']  as num?)?.toDouble() ?? 0;
        _creditsCurr = d['currency'] ?? 'NGN';
      });
    } catch (_) {}
  }

  // XAMETEL_CALL_OPTIONS_V1: call options (provider, type, caller ID) in a collapsible bar on the keypad.
  // Labels, availability and messages come from /api/xametel/config, so new options need no app release.
  Future<void> _xtLoadConfig() async {
    try {
      const st = FlutterSecureStorage();
      final route = await st.read(key: 'xame:callRoute');
      final cid = await st.read(key: 'xame:callerId');
      final open = await st.read(key: 'xame:callOptsOpen');
      if (mounted) {
        setState(() {
          _xtRoute = route == 'sip' ? 'sip' : 'phone';
          _xtCallerId = cid == 'personal' ? 'personal' : 'general';
          _xtOptsOpen = open == '1';
        });
      }
      final r = await http.get(Uri.parse('${widget.serverUrl}/api/xametel/config'), headers: await _xmAuthHeaders())
          .timeout(const Duration(seconds: 8));
      final d = jsonDecode(r.body);
      if (d is Map && d['success'] == true && mounted) setState(() => _xtCfg = Map<String, dynamic>.from(d));
    } catch (_) {}
  }

  bool get _xtUkAvailable => _sipRates['NG'] is num;
  List _xtOwned() => (((_xtCfg['personal'] as Map?) ?? const {})['owns'] as List?) ?? const [];
  bool get _xtOwnsLine => _xtOwned().any((l) => l is Map && l['status'] == 'owned');
  // XAMETEL_ROUTE_CFG_V1: route labels, hints and note come from /api/xametel/config (fallback: today's US / UK)
  Map _xtRouteCfg() => ((_xtCfg['route'] as Map?) ?? const {});
  Map? _xtRouteChoice(String v) { final list = (_xtRouteCfg()['choices'] as List?) ?? const []; for (final c in list) { if (c is Map && c['value'] == v) return c; } return null; }
  String _xtRouteLabel(String v, String fallback) => (_xtRouteChoice(v)?['label'] ?? fallback).toString();
  String? _xtRouteHint(String v, String? fallback) { final h = _xtRouteChoice(v)?['hint']; return h == null ? fallback : (h.toString().isEmpty ? null : h.toString()); }
  String _xtRouteNote(String v) => (_xtRouteChoice(v)?['note'] ?? '').toString();
  bool get _xtShowType => _xtRouteCfg()['showType'] != false;
  String _xtMsg(String key, String fallback) => ((((_xtCfg['messages'] as Map?) ?? const {})[key]) ?? fallback).toString();
  Map? _xtCidChoice(String v) {
    final list = (((_xtCfg['callerId'] as Map?) ?? const {})['choices'] as List?) ?? const [];
    for (final c in list) {
      if (c is Map && c['value'] == v) return c;
    }
    return null;
  }

  void _xtSetRoute(String v) {
    setState(() => _xtRoute = v);
    const FlutterSecureStorage().write(key: 'xame:callRoute', value: v);
  }

  void _xtToggleOpen() {
    setState(() => _xtOptsOpen = !_xtOptsOpen);
    const FlutterSecureStorage().write(key: 'xame:callOptsOpen', value: _xtOptsOpen ? '1' : '0');
  }

  Future<void> _xtSetCallerId(String v) async {
    if (v == 'personal' && !_xtOwnsLine) {
      final text = _xtMsg('noPersonal', "You don't have a personal number yet. Purchase one.");
      try { await FlutterTts().speak(text); } catch (_) {}
      if (!mounted) return;
      final go = await showModalBottomSheet<bool>(
        context: context,
        backgroundColor: XameColors.darkSurface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (c) => Padding(
          padding: EdgeInsets.fromLTRB(24, 24, 24, 24 + MediaQuery.of(c).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Personal number', style: TextStyle(color: XameColors.primary, fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Text(text, style: const TextStyle(color: Colors.white70, fontSize: 14)),
            const SizedBox(height: 20),
            Row(children: [
              Expanded(child: OutlinedButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Not now', style: TextStyle(color: Colors.white70)))),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: XameColors.accent, foregroundColor: Colors.black),
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Get a number', style: TextStyle(fontWeight: FontWeight.w700)))),
            ]),
          ]),
        ),
      );
      if (go == true && mounted) _xtOpenNumbers();
      return;
    }
    setState(() => _xtCallerId = v);
    await const FlutterSecureStorage().write(key: 'xame:callerId', value: v);
  }

  void _xtOpenNumbers() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => XameTelNumbersScreen(serverUrl: widget.serverUrl, config: _xtCfg)))
        .then((_) { if (mounted) _xtLoadConfig(); });
  }

  Widget _xtOptionsBar(BuildContext context) {
    final personal = _xtCidChoice('personal');
    final personalAvail = personal?['available'] == true;
    final isUk = _xtRoute == 'sip';
    final summary = '${_xtRouteLabel(isUk ? 'sip' : 'phone', isUk ? 'UK' : 'US')}${_xtShowType ? ' · ${isUk ? 'SIP' : 'Phone'}' : ''} · ${_xtCallerId == 'personal' ? 'Personal' : 'General'}'; // XAMETEL_ROUTE_CFG_V1
    Widget seg(String label, bool selected, VoidCallback? onTap, {String? hint}) {
      final enabled = onTap != null;
      return Expanded(child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected ? XameColors.accent.withValues(alpha: 0.18) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: selected ? XameColors.accent : context.xMuted.withValues(alpha: 0.3)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: TextStyle(
              color: !enabled ? context.xMuted.withValues(alpha: 0.5) : (selected ? XameColors.accent : context.xText),
              fontWeight: FontWeight.w700, fontSize: 13)),
            if (hint != null) Text(hint, style: TextStyle(color: context.xMuted, fontSize: 9)),
          ]),
        ),
      ));
    }
    Widget row(String title, List<Widget> segs) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(color: context.xMuted, fontSize: 11, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Row(children: segs),
      ]),
    );
    return Container(
      padding: EdgeInsets.fromLTRB(14, 10, 14, _xtOptsOpen ? 12 : 10),
      decoration: BoxDecoration(
        color: context.xText.withOpacity(0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.xMuted.withValues(alpha: 0.25))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _xtToggleOpen,
          child: Row(children: [
            Icon(Icons.tune_rounded, size: 18, color: context.xMuted),
            const SizedBox(width: 8),
            Expanded(child: Text(summary, style: TextStyle(color: context.xText, fontSize: 13, fontWeight: FontWeight.w600))),
            Icon(_xtOptsOpen ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, color: context.xMuted, size: 20),
          ]),
        ),
        if (_xtOptsOpen) ...[
          row((_xtRouteCfg()['title'] ?? 'Provider').toString(), [ // XAMETEL_ROUTE_CFG_V1
            seg(_xtRouteLabel('phone', 'US'), !isUk, () => _xtSetRoute('phone'), hint: _xtRouteHint('phone', null)),
            const SizedBox(width: 6),
            seg(_xtRouteLabel('sip', 'UK'), isUk, _xtUkAvailable ? () => _xtSetRoute('sip') : null, hint: _xtUkAvailable ? _xtRouteHint('sip', 'Nigeria only') : 'Unavailable'),
          ]),
          if (_xtShowType) row('Type', [
            seg('Phn', !isUk, isUk ? null : () {}, hint: isUk ? 'Soon' : null),
            const SizedBox(width: 6),
            seg('SIP', isUk, isUk ? () {} : null, hint: isUk ? null : 'Soon'),
          ]),
          row('Caller ID', [
            seg('General', _xtCallerId == 'general', () => _xtSetCallerId('general')),
            const SizedBox(width: 6),
            seg('Personal', _xtCallerId == 'personal', personalAvail ? () => _xtSetCallerId('personal') : null,
                hint: personalAvail ? (_xtOwnsLine ? null : 'Get a number') : (personal?['hint'] ?? 'Unavailable').toString()),
          ]),
          if (personalAvail) Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _xtOpenNumbers,
              child: Text(_xtOwnsLine ? 'My number' : 'Get a number', style: TextStyle(color: XameColors.accent, fontSize: 12, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ]),
    );
  }

  Future<void> _loadRates() async {
    try {
      final r = await http.get(Uri.parse(
          '${widget.serverUrl}/api/call-credits/rates'))
          .timeout(const Duration(seconds: 8));
      final d = jsonDecode(r.body);
      if (d['success'] == true && mounted)
        setState(() { _rates = d['rates'] ?? {}; _sipRates = d['sipRates'] ?? {}; _sipBlock = (d['sipBlock'] ?? '').toString(); }); // XAMETEL_SIP_PRICE_UI_V1
      _xtLoadConfig(); // XAMETEL_CALL_OPTIONS_V1
    } catch (_) {}
  }

  Future<void> _loadCountries() async {
    try {
      final r = await http.get(Uri.parse(
          'https://countriesnow.space/api/v0.1/countries/currency'))
          .timeout(const Duration(seconds: 10));
      final d = jsonDecode(r.body);
      final List data = d['data'] ?? [];
      final List<_Country> loaded = [];
      // dial codes map
      final Map<String,String> dialMap = {
        'NG':'+234','US':'+1','GB':'+44','GH':'+233','KE':'+254',
        'ZA':'+27','CM':'+237','SN':'+221','CI':'+225','FR':'+33',
        'DE':'+49','CA':'+1','AU':'+61','IN':'+91','AE':'+971',
        'BR':'+55','PH':'+63','ZM':'+260','UG':'+256','TZ':'+255',
        'RW':'+250','EG':'+20','SA':'+966','JP':'+81','SG':'+65',
        'MY':'+60','ZW':'+263','ET':'+251','MX':'+52','TR':'+90',
        'PK':'+92','ID':'+62','QA':'+974','KW':'+965','IT':'+39',
        'ES':'+34','NL':'+31','SE':'+46','NO':'+47','CH':'+41',
        'NZ':'+64','AR':'+54','CL':'+56','CO':'+57','PE':'+51',
        'VE':'+58','UA':'+380','PL':'+48','RU':'+7','CN':'+86',
        'KR':'+82','TH':'+66','VN':'+84','BD':'+880','LK':'+94',
        'MM':'+95','KH':'+855','TW':'+886','HK':'+852','IR':'+98',
        'IQ':'+964','IL':'+972','JO':'+962','LB':'+961','KZ':'+7',
        'UZ':'+998','AZ':'+994','AM':'+374','GE':'+995','BY':'+375',
        'LT':'+370','LV':'+371','EE':'+372','MD':'+373','RS':'+381',
        'HR':'+385','BA':'+387','MK':'+389','AL':'+355','CY':'+357',
        'MT':'+356','LU':'+352','BE':'+32','AT':'+43','DK':'+45',
        'FI':'+358','PT':'+351','GR':'+30','CZ':'+420','SK':'+421',
        'HU':'+36','RO':'+40','BG':'+359','SI':'+386','IS':'+354',
        'TN':'+216','MA':'+212','DZ':'+213','LY':'+218','SD':'+249',
        'NG':'+234','GH':'+233','SN':'+221','CI':'+225','CM':'+237',
        'CD':'+243','AO':'+244','MZ':'+258','MG':'+261','TZ':'+255',
        'UG':'+256','RW':'+250','ET':'+251','KE':'+254','ZA':'+27',
        'ZM':'+260','ZW':'+263','BW':'+267','NA':'+264','LS':'+266',
        'SZ':'+268','MU':'+230','SC':'+248','DJ':'+253','SO':'+252',
        'ER':'+291','SS':'+211','TD':'+235','CF':'+236','CG':'+242',
        'GA':'+241','GQ':'+240','ST':'+239','GW':'+245','GN':'+224',
        'SL':'+232','LR':'+231','ML':'+223','BF':'+226','NE':'+227',
        'BJ':'+229','TG':'+228','GH':'+233','GM':'+220','CV':'+238',
        'MR':'+222','NI':'+505','CR':'+506','PA':'+507','CU':'+53',
        'DO':'+1','HT':'+509','JM':'+1','TT':'+1','BB':'+1',
        'GY':'+592','SR':'+597','BO':'+591','PY':'+595','UY':'+598',
        'EC':'+593','GT':'+502','HN':'+504','SV':'+503','BZ':'+501',
        'MX':'+52','NZ':'+64','FJ':'+679','PG':'+675','SB':'+677',
        'VU':'+678','WS':'+685','TO':'+676','KI':'+686','FM':'+691',
        'MH':'+692','PW':'+680','NR':'+674','TV':'+688','CK':'+682',
      };
      for (final c in data) {
        final code = c['iso2'] as String? ?? '';
        if (code.isEmpty) continue;
        final currency = c['currency'] as String? ?? 'USD';
        final name = c['name'] as String? ?? code;
        final dial = dialMap[code] ?? '';
        if (dial.isEmpty) continue;
        loaded.add(_Country(
          code: code, dial: dial,
          flag: _flag(code), name: name,
          currency: currency, fxRate: 1.0,
        ));
      }
      loaded.sort((a, b) => a.name.compareTo(b.name));
      if (mounted) setState(() {
        _countries = loaded;
        // Keep current country if still valid
        final match = loaded.where((c) => c.code == _country.code);
        if (match.isNotEmpty) _country = match.first;
      });
    } catch (_) {}
  }

  Future<void> _loadFxRates() async {
    try {
      final r = await http.get(Uri.parse(
          'https://open.er-api.com/v6/latest/NGN'))
          .timeout(const Duration(seconds: 8));
      final d = jsonDecode(r.body);
      final rates = Map<String, double>.from(
        (d['rates'] as Map? ?? {}).map((k, v) => MapEntry(k, (v as num).toDouble()))
      );
      rates['NGN'] = 1.0;
      if (mounted) setState(() => _fxRates = rates);
    } catch (_) {}
  }

  Future<void> _loadRecents() async {
    if (_recentsLoading) return;
    setState(() => _recentsLoading = true);
    try {
      final r = await http.get(Uri.parse(
          '${widget.serverUrl}/api/call-history/${widget.userId}'))
          .timeout(const Duration(seconds: 8));
      final d = jsonDecode(r.body);
      if (d['success'] == true && mounted) {
        setState(() {
          _recents = (d['calls'] as List? ?? [])
            .map((c) => _CallRecord.fromJson(
                Map<String, dynamic>.from(c)))
            .toList();
        });
      }
    } catch (_) {}
    if (mounted) setState(() => _recentsLoading = false);
  }

  Future<void> _fetchInviteCode() async {
    _xameInviteCode = widget.userId;
    try {
      final r = await http
          .get(Uri.parse('${widget.serverUrl}/api/rewards/${widget.userId}'))
          .timeout(const Duration(seconds: 8));
      final d = jsonDecode(r.body);
      final c = d['account']?['referralCode'];
      if (c is String && c.isNotEmpty) _xameInviteCode = c;
    } catch (_) {}
  }

  bool _contactsDisclosureDeclined = false;

  Future<bool> _ensureContactsDisclosure() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('contacts_disclosure_accepted_v1') == true) return true;
    if (_contactsDisclosureDeclined || !mounted) return false;
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Find friends on XamePage'),
        content: const Text(
          'XamePage collects the phone numbers saved in your contacts and '
          'sends them to our server, where they are compared with registered '
          'XamePage users to show which of your contacts are already on '
          'XamePage. These numbers are used only for this purpose and are '
          'not shared with other companies or used for advertising. Your '
          'contact names stay on your device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('No thanks'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Accept'),
          ),
        ],
      ),
    );
    if (accepted == true) {
      await prefs.setBool('contacts_disclosure_accepted_v1', true);
      return true;
    }
    _contactsDisclosureDeclined = true;
    return false;
  }

  Future<void> _loadContacts() async {
    if (_contactsLoading) return;
    if (!await _ensureContactsDisclosure()) return;
    // Check current status first — only request if not yet determined
    PermissionStatus status = await Permission.contacts.status;
    if (status.isDenied) {
      status = await Permission.contacts.request();
    }
    if (status.isDenied || status.isPermanentlyDenied) {
      if (mounted) {
        _snack('Contacts permission denied');
        if (status.isPermanentlyDenied) openAppSettings();
      }
      return;
    }
    // Only show spinner if no cached contacts yet
    if (_contacts.isEmpty) setState(() => _contactsLoading = true);
    try {
      final raw = await FlutterContacts.getContacts(withProperties: true);
      final Map<String, _DevContact> byName = {};
      for (final c in raw) {
        final name = c.displayName.trim();
        if (name.isEmpty) continue;
        final phones = c.phones
            .map((p) => p.number.replaceAll(RegExp(r'\s'), ''))
            .where((p) => p.isNotEmpty)
            .toList();
        if (phones.isEmpty) continue;
        if (!byName.containsKey(name)) {
          byName[name] = _DevContact(name: name, phones: []);
        }
        byName[name]!.phones.addAll(phones);
      }
      final sorted = byName.values.toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      // Persist to cache for instant load next time
      await CacheService.saveDevContacts(sorted.map((c) => {
        'name':   c.name,
        'phones': c.phones,
      }).toList());
      if (mounted) setState(() {
        _contacts       = sorted;
        _contactsLoaded = true;
        _contactsLoading = false;
      });

      // Match contacts against XamePage users
      await _matchXameContacts(sorted);

    } catch (e) {
      if (mounted) setState(() => _contactsLoading = false);
      _snack('Failed to load contacts');
    }
  }

  Future<void> _matchXameContacts(List<_DevContact> contacts) async {
    try {
      // Collect all phone numbers
      final allPhones = contacts
          .expand((c) => c.phones)
          .toSet()
          .toList();
      if (allPhones.isEmpty) return;
      final xmToken = await const FlutterSecureStorage().read(key: 'xame:sessionToken');

      // Batch send to server in chunks of 200
      final Map<String, dynamic> matched = {};
      for (int i = 0; i < allPhones.length; i += 200) {
        final chunk = allPhones.sublist(i, (i + 200).clamp(0, allPhones.length));
        final r = await http.post(
          Uri.parse('${widget.serverUrl}/api/contacts/match'),
          headers: {'Content-Type': 'application/json', if (xmToken != null && xmToken.isNotEmpty) 'Authorization': 'Bearer $xmToken'},
          body: jsonEncode({'phones': chunk}),
        ).timeout(const Duration(seconds: 15));
        final d = jsonDecode(r.body);
        if (d['success'] == true) {
          matched.addAll(Map<String, dynamic>.from(d['matched'] ?? {}));
        }
      }
      if (matched.isEmpty || !mounted) return;

      // Mark matching contacts as isOnXame
      bool anyMatch = false;
      for (final c in contacts) {
        for (final phone in c.phones) {
          final normalized = phone.replaceAll(RegExp(r'[\s\-().]'), '');
          if (matched.containsKey(normalized)) {
            c.isOnXame = true;
            anyMatch = true;
            break;
          }
        }
      }
      if (anyMatch && mounted) setState(() {});
    } catch (_) {
      // Silent fail — contact matching is non-critical
    }
  }

  // ── Native call via tel: URI ─────────────────────────────────────────────────
  // ── PSTN call via Twilio ──────────────────────────────────────────────────
  // Shows a confirmation sheet with rate and balance before calling.
  // Server handles Twilio call creation, credit deduction, and call logging.
  // ── PSTN call via Twilio ──────────────────────────────────────────────────
  // Shows a confirmation sheet with rate and balance before calling.
  // Server handles Twilio call creation, credit deduction, and call logging.
  Future<void> _callNumber(String number) async {
    if (number.isEmpty) { _snack('No number entered'); return; }
    // XAMETEL_TRUNK_ZERO_APP_V1: drop the trunk 0 typed after the country code
    final full = (number.startsWith('+')
        ? number : '${_country.dial}$number')
        .replaceFirstMapped(RegExp(r'^\+(234|233|254)0'), (m) => '+${m[1]}');

    // Auto-detect country from dialed number
    if (number.startsWith('+')) {
      final matched = _countries.where((c) =>
        c.dial.isNotEmpty && number.startsWith(c.dial)
      ).toList();
      matched.sort((a, b) => b.dial.length.compareTo(a.dial.length));
      // XAMETEL_NANP_V1: +1 is shared by the US, Canada and the Caribbean; the area code decides the country (default US)
      if (number.startsWith('+1') && matched.length > 1) {
        final digits = number.replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.length >= 4) {
          final area = digits.substring(1, 4);
          const nanp = <String, String>{
            '242': 'BS', '246': 'BB', '264': 'AI', '268': 'AG', '284': 'VG', '340': 'VI', '345': 'KY', '441': 'BM',
            '473': 'GD', '649': 'TC', '658': 'JM', '664': 'MS', '670': 'MP', '671': 'GU', '684': 'AS', '721': 'SX',
            '758': 'LC', '767': 'DM', '784': 'VC', '787': 'PR', '809': 'DO', '829': 'DO', '849': 'DO', '868': 'TT',
            '869': 'KN', '876': 'JM', '939': 'PR',
            '204': 'CA', '226': 'CA', '236': 'CA', '249': 'CA', '250': 'CA', '257': 'CA', '263': 'CA', '289': 'CA',
            '306': 'CA', '343': 'CA', '354': 'CA', '365': 'CA', '367': 'CA', '368': 'CA', '382': 'CA', '387': 'CA',
            '403': 'CA', '416': 'CA', '418': 'CA', '428': 'CA', '431': 'CA', '437': 'CA', '438': 'CA', '450': 'CA',
            '460': 'CA', '468': 'CA', '474': 'CA', '506': 'CA', '514': 'CA', '519': 'CA', '548': 'CA', '579': 'CA',
            '581': 'CA', '584': 'CA', '587': 'CA', '604': 'CA', '613': 'CA', '639': 'CA', '647': 'CA', '672': 'CA',
            '683': 'CA', '705': 'CA', '709': 'CA', '742': 'CA', '753': 'CA', '778': 'CA', '780': 'CA', '782': 'CA',
            '807': 'CA', '819': 'CA', '825': 'CA', '867': 'CA', '873': 'CA', '879': 'CA', '902': 'CA', '905': 'CA',
          };
          final want = nanp[area] ?? 'US';
          final pick = matched.firstWhere((c) => c.code == want,
              orElse: () => matched.firstWhere((c) => c.code == 'US', orElse: () => matched.first));
          matched.remove(pick);
          matched.insert(0, pick);
        }
      }
      if (matched.isNotEmpty && mounted) {
        setState(() => _country = matched.first);
        _country = matched.first;
      }
    }

    // Get rate for this country from already-loaded _rates map
    if (_rates[_country.code] == null) { _snack('Calls to ${_country.name} are not available yet'); return; }
    final rateData   = _rates[_country.code] ?? _rates['default'];
    var rate       = ((rateData is Map ? rateData['rate'] : rateData) ?? 20).toDouble();
    // XAMETEL_ONNET_UI_V1: a number owned by another XameTel user is called app to app at the on-net rate
    bool xtOnnet = false;
    try {
      final xr = await http.get(Uri.parse('${widget.serverUrl}/api/xametel/onnet').replace(queryParameters: {'to': full}),
          headers: await _xmAuthHeaders()).timeout(const Duration(seconds: 5));
      final xd = jsonDecode(xr.body);
      if (xd is Map && xd['onnet'] == true && xd['rate'] is num) {
        xtOnnet = true;
        rate = (xd['rate'] as num).toDouble();
      }
    } catch (_) {}
    final currency   = _country.currency;
    final fxRate     = _fxRates[currency] ?? 1.0;
    final rateLocal  = (rate * fxRate).toStringAsFixed(2);
    final rateDisplay = '$_creditsCurr ${rate.toStringAsFixed(2)}'; // XAMETEL_RATE_NGN_V1: shown in the balance currency, as charged

    // Show confirmation sheet before calling
    if (!mounted) return;
    final routeSel = ValueNotifier<String>('phone');
    // XAMETEL_ROUTE_LATCH_V1: remember the last Phone number / SIP choice on this phone
    try {
      final savedRoute = await const FlutterSecureStorage().read(key: 'xame:callRoute');
      if (savedRoute == 'sip') routeSel.value = 'sip';
    } catch (_) {}
    routeSel.addListener(() {
      const FlutterSecureStorage().write(key: 'xame:callRoute', value: routeSel.value);
    }); // XAMETEL_ROUTE_UI_V1: Phone number / SIP choice for this call
    // XAMETEL_SIP_PRICE_UI_V1: price shown and checked follows the selected route
    final double? sipRateNow = (_country.code == 'NG' && _sipRates['NG'] is num) ? (_sipRates['NG'] as num).toDouble() : null;
    double xtEff() => (!xtOnnet && sipRateNow != null && routeSel.value == 'sip') ? sipRateNow : rate; // XAMETEL_ONNET_UI_V1
    // XAMETEL_SIP_BLOCK_UI_V1: SIP is refused by the server for blocked prefixes, so warn and disable Call Now
    bool xtBlocked() {
      if (xtOnnet || !(sipRateNow != null && routeSel.value == 'sip')) return false; // XAMETEL_ONNET_UI_V1
      final digits = full.replaceAll('+', '');
      return _sipBlock.split(',').map((x) => x.trim().replaceAll('+', '')).where((x) => x.isNotEmpty).any((p) => digits.startsWith(p));
    }
    // XAMETEL_CALL_OPTIONS_V1: one-line summary of the choices made in the Call options bar
    String xtSummary() {
      final uk = !xtOnnet && _country.code == 'NG' && sipRateNow != null && routeSel.value == 'sip';
      if (xtOnnet) return 'XameTel to XameTel · ${_xtCallerId == 'personal' ? 'Personal' : 'General'}'; // XAMETEL_ONNET_UI_V1
      final xtRl = _xtRouteLabel(uk ? 'sip' : 'phone', uk ? 'UK' : 'US'); final xtNote = _xtRouteNote(uk ? 'sip' : 'phone'); // XAMETEL_ROUTE_CFG_V1
      return '$xtRl${_xtShowType ? ' · ${uk ? 'SIP' : 'Phone'}' : ''} · ${_xtCallerId == 'personal' ? 'Personal' : 'General'}${xtNote.isNotEmpty ? '\n$xtNote' : ''}';
    }
    String xtRateText() => (!xtOnnet && sipRateNow != null && routeSel.value == 'sip') ? '$_creditsCurr ${sipRateNow.toStringAsFixed(2)}' : rateDisplay; // XAMETEL_RATE_NGN_V1
    final xtPickOpen = ValueNotifier<bool>(false); // XAMETEL_SHEET_CHANGE_V1: choose route and caller ID inside this sheet
    final xtCidTick = ValueNotifier<int>(0);
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: XameColors.darkSurface,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => ValueListenableBuilder<String>(valueListenable: routeSel, builder: (_c, _rv, _ch) => Padding(
        padding: EdgeInsets.fromLTRB(24, 24, 24, 24 + MediaQuery.of(context).viewPadding.bottom), // NAVBAR_INSET_V1
        child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('📞 Confirm Call',
              style: TextStyle(color: XameColors.primary,
                  fontSize: 17, fontWeight: FontWeight.w700)),
          SizedBox(height: 16),
          // Number row
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: XameColors.darkBg,
                borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              Text(_country.flag,
                  style: TextStyle(fontSize: 22)),
              SizedBox(width: 10),
              Expanded(child: Text(full,
                  style: TextStyle(color: XameColors.primary,
                      fontSize: 18, fontWeight: FontWeight.w700,
                      letterSpacing: 1))),
            ]),
          ),
          SizedBox(height: 12),
          // XAMETEL_CALL_OPTIONS_V1: the switches live in the Call options bar; the sheet shows the choice with Change
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(color: XameColors.darkBg, borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              const Icon(Icons.tune_rounded, size: 16, color: Colors.white54),
              const SizedBox(width: 8),
              Expanded(child: ValueListenableBuilder<int>(valueListenable: xtCidTick, builder: (_a, _b, _c2) => Text(xtSummary(), style: const TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600)))),
              GestureDetector(
                onTap: () => xtPickOpen.value = !xtPickOpen.value, // XAMETEL_SHEET_CHANGE_V1
                child: ValueListenableBuilder<bool>(valueListenable: xtPickOpen, builder: (_a, open, _c2) => Text(open ? 'Done' : 'Change', style: TextStyle(color: XameColors.accent, fontSize: 13, fontWeight: FontWeight.w700))),
              ),
            ]),
          ),
          const SizedBox(height: 12),

// XAMETEL_SHEET_CHANGE_V1: inline chooser for route and caller ID
          ValueListenableBuilder<bool>(valueListenable: xtPickOpen, builder: (_p, open, _w) => !open ? const SizedBox.shrink() : ValueListenableBuilder<int>(valueListenable: xtCidTick, builder: (_q, _t, _w2) {
            Widget chip(String label, bool sel, VoidCallback? onTap, {String? hint}) => Expanded(child: GestureDetector(
              behavior: HitTestBehavior.opaque, onTap: onTap,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 9),
                decoration: BoxDecoration(
                  color: sel ? XameColors.accent.withValues(alpha: 0.18) : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: sel ? XameColors.accent : Colors.white24)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(label, style: TextStyle(color: onTap == null ? Colors.white30 : (sel ? XameColors.accent : Colors.white), fontWeight: FontWeight.w700, fontSize: 13)),
                  if (hint != null) Text(hint, style: const TextStyle(color: Colors.white54, fontSize: 9)),
                ]),
              ),
            ));
            final isSip = routeSel.value == 'sip';
            final pers = _xtCallerId == 'personal';
            return Padding(padding: const EdgeInsets.only(bottom: 12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (!xtOnnet) ...[
                Text((_xtRouteCfg()['title'] ?? 'Provider').toString(), style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(children: [
                  chip(_xtRouteLabel('phone', 'US'), !isSip, () { routeSel.value = 'phone'; _xtSetRoute('phone'); xtCidTick.value++; }, hint: _xtRouteHint('phone', null)),
                  const SizedBox(width: 6),
                  chip(_xtRouteLabel('sip', 'UK'), isSip, sipRateNow != null ? () { routeSel.value = 'sip'; _xtSetRoute('sip'); xtCidTick.value++; } : null, hint: sipRateNow != null ? _xtRouteHint('sip', 'Nigeria only') : 'Unavailable'),
                ]),
                const SizedBox(height: 10),
              ],
              const Text('Caller ID', style: TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Row(children: [
                chip((_xtCidChoice('general')?['label'] ?? 'General').toString(), !pers, () async { await _xtSetCallerId('general'); xtCidTick.value++; }),
                const SizedBox(width: 6),
                chip((_xtCidChoice('personal')?['label'] ?? 'Personal').toString(), pers, () async { await _xtSetCallerId('personal'); xtCidTick.value++; }),
              ]),
            ]));
          })),
// Rate and balance
          Row(children: [
            Expanded(child: Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 14, vertical: 10),
              decoration: BoxDecoration(color: XameColors.darkBg,
                  borderRadius: BorderRadius.circular(10)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text('Rate / min',
                    style: TextStyle(color: Colors.white54, fontSize: 11)),
                SizedBox(height: 4),
                Text(xtRateText(),
                    style: TextStyle(color: XameColors.primary,
                        fontSize: 15, fontWeight: FontWeight.w700)),
              ]),
            )),
            const SizedBox(width: 10),
            Expanded(child: Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 14, vertical: 10),
              decoration: BoxDecoration(color: XameColors.darkBg,
                  borderRadius: BorderRadius.circular(10)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const Text('Your Balance',
                    style: TextStyle(color: Colors.white54, fontSize: 11)),
                const SizedBox(height: 4),
                Text('$_creditsCurr ${_credits.toStringAsFixed(2)}',
                    style: TextStyle(
                        color: _credits >= xtEff()
                            ? XameColors.accent
                            : XameColors.danger,
                        fontSize: 15, fontWeight: FontWeight.w700)),
              ]),
            )),
          ]),
          if (xtBlocked()) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: XameColors.danger.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: XameColors.danger.withValues(alpha: 0.2))),
              child: Text('UK is not available for this number. Choose US to call it.',
                  style: TextStyle(color: XameColors.danger, fontSize: 12)),
            ),
          ],
          if (_credits < xtEff()) ...[
            SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: XameColors.danger.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: XameColors.danger.withValues(alpha: 0.2))),
              child: Row(children: [
                Icon(Icons.warning_amber_rounded,
                    color: XameColors.danger, size: 16),
                SizedBox(width: 8),
                Expanded(child: Text(
                  'Insufficient credits. Top up to continue.',
                  style: TextStyle(
                      color: XameColors.danger, fontSize: 12))),
              ]),
            ),
          ],
          SizedBox(height: 20),
          Row(children: [
            Expanded(child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                  side: BorderSide(color: XameColors.darkSurface.withValues(alpha: 0.5)),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12))),
              onPressed: () => Navigator.pop(_, false),
              child: Text('Cancel',
                  style: TextStyle(color: Colors.white70)))),
            const SizedBox(width: 12),
            Expanded(flex: 2, child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: (_credits >= xtEff() && !xtBlocked())
                      ? XameColors.accent
                      : Colors.grey,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12))),
              onPressed: (_credits >= xtEff() && !xtBlocked())
                  ? () => Navigator.pop(_, true)
                  : null,
              child: const Text('Call Now',
                  style: TextStyle(fontWeight: FontWeight.w700,
                      fontSize: 15)))),
          ]),
        ]),
      ),
      ),
    );

    if (confirmed != true) return;

    // XAMETEL_SDK_CALL_V1: in-app audio call through the Twilio Voice SDK
    final micStatus = await Permission.microphone.request();
    if (!micStatus.isGranted) {
      _snack('Microphone permission is needed to place a call');
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => XameTelOutgoingCallScreen(to: full, route: (_country.code == 'NG' && sipRateNow != null) ? routeSel.value : 'phone', callerId: _xtCallerId),
    ));
    if (mounted) _loadCredits();
    return;

    // Initiate call via server → Twilio
    _snack('📞 Connecting…');
    try {
      final xmTok = await const FlutterSecureStorage().read(key: 'xame:sessionToken');
      final r = await http.post(
        Uri.parse('${widget.serverUrl}/api/pstn/call'),
        headers: {'Content-Type': 'application/json', if (xmTok != null && xmTok.isNotEmpty) 'Authorization': 'Bearer $xmTok'},
        body: jsonEncode({
          'userId':      widget.userId,
          'to':          full,
          'countryCode': _country.code,
        }),
      ).timeout(const Duration(seconds: 20));

      final d = jsonDecode(r.body);
      if (d['success'] == true) {
        // Deduct from local balance to reflect server deduction
        setState(() {
          _credits = (_credits -
              ((d['deducted'] as num?)?.toDouble() ?? rate.toDouble()))
              .clamp(0.0, double.infinity);
        });
        _snack('📞 Call connected');
      } else {
        _snack('❌ ${d['message'] ?? 'Call failed'}');
      }
    } catch (_) {
      _snack('❌ Call failed — check connection');
    }
  }

  
  Future<void> _smsNumber(String number) async {
    if (number.isEmpty) { _snack('No number entered'); return; }
    final full = number.startsWith('+')
        ? number : '${_country.dial}$number';

    const smsCost = 5.0;
    if (_credits < smsCost) {
      _snack('Insufficient credits. SMS costs 5 credits.'); return;
    }

    final msgCtrl = TextEditingController();
    if (!mounted) return;

    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1A2332),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: Padding(padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('✉️ Send SMS',
                style: TextStyle(color: Colors.white,
                    fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: Text('To: $full',
                  style: const TextStyle(color: Colors.white54, fontSize: 13),
                  overflow: TextOverflow.ellipsis)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: const Color(0x1A00FF88),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0x3300FF88))),
                child: const Text('5 credits',
                    style: TextStyle(color: Color(0xFF00FF88), fontSize: 11))),
            ]),
            const SizedBox(height: 14),
            TextField(controller: msgCtrl, maxLines: 4,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Type your message…',
                hintStyle: const TextStyle(color: Colors.white38),
                filled: true, fillColor: const Color(0xFF0D1520),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Colors.white12)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: Colors.white12)),
                contentPadding: const EdgeInsets.all(12))),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.white24),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel',
                    style: TextStyle(color: Colors.white)))),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00FF88),
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                onPressed: () {
                  if (msgCtrl.text.trim().isEmpty) return;
                  Navigator.pop(ctx, true);
                },
                child: const Text('Send SMS',
                    style: TextStyle(fontWeight: FontWeight.w700,
                        fontSize: 15)))),
            ]),
          ]),
        ),
      ),
    );

    if (sent != true || !mounted) return;
    final msg = msgCtrl.text.trim();
    if (msg.isEmpty) return;

    _snack('Sending…');
    try {
      final r = await http.post(
        Uri.parse('${widget.serverUrl}/api/pstn/sms'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'userId':  widget.userId,
          'to':      full,
          'message': msg,
        }),
      ).timeout(const Duration(seconds: 15));
      final d = jsonDecode(r.body);
      if (d['success'] == true) {
        setState(() => _credits = (_credits - smsCost).clamp(0.0, double.infinity));
        _snack('✅ SMS sent!');
      } else {
        _snack('❌ ${d['message'] ?? 'SMS failed'}');
      }
    } catch (_) {
      _snack('❌ SMS failed — check connection');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(color: Colors.white)),
      backgroundColor: const Color(0xFF1E1E2E),
      duration: const Duration(seconds: 2)));
  }

  void _showTopUpSheet() {
    showModalBottomSheet(
      context:            context,
      backgroundColor:    XameColors.darkSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _TopUpSheet(
        userId:      widget.userId,
        serverUrl:   widget.serverUrl,
        currency:    _creditsCurr,
        onSuccess:   (newBalance) {
          setState(() => _credits = newBalance);
          Navigator.pop(context);
          _snack('Recharge successful! Balance: $_creditsCurr ${newBalance.toStringAsFixed(2)}');
        },
      ),
    );
  }

  void _pickCountry() {
    showModalBottomSheet(
      context:         context,
      backgroundColor: XameColors.darkSurface,
      isScrollControlled: true,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _CountryPicker(
        countries: _countries,
        selected:  _country,
        onSelect:  (c) {
          setState(() => _country = c);
          Navigator.pop(context);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: XameColors.darkBg,
      body: Column(children: [
        // ── XameTel header ───────────────────────────────────────
        Container(
          color: XameColors.darkBg,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('XameTel',
              style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            const Text('Fast & cheap internet calls to all global networks and landlines',
              style: TextStyle(color: Colors.white54, fontSize: 11)),
          ]),
        ),
        // ── Credits bar ──────────────────────────────────────────
        _CreditsBar(
          credits:  _credits,
          currency: _creditsCurr,
          hidden:   _creditsHidden,
          onToggle: () async {
          setState(() => _creditsHidden = !_creditsHidden);
          final p = await SharedPreferences.getInstance();
          await p.setBool('phone:creditsHidden', _creditsHidden);
        },
          onTopUp:  () => _showTopUpSheet(),
        ),
        // ── Tab bar ──────────────────────────────────────────────
        Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: context.xCard))),
          child: TabBar(
            controller:           _tab,
            indicatorColor:       XameColors.accent,
            indicatorWeight:      2,
            labelColor:           XameColors.accent,
            unselectedLabelColor: context.xMuted,
            labelStyle: const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w600),
            dividerColor: Colors.transparent,
            tabs: const [
              Tab(text: 'Recents'),
              Tab(text: 'Contacts'),
              Tab(text: 'Keypad'),
            ],
          ),
        ),
        // ── Tab views ────────────────────────────────────────────
        Expanded(child: TabBarView(
          controller: _tab,
          children: [
            // Recents
            _RecentsTab(
              records:  _recents,
              loading:  _recentsLoading,
              userId:   widget.userId,
              onCall:   (n) => _callNumber(n),
              onRefresh: _loadRecents,
            ),
            // Contacts
            _ContactsTab(
              contacts:     _contacts,
              loading:      _contactsLoading,
              loaded:       _contactsLoaded,
              q:            _q,
              onQChange:    (v) => setState(() => _q = v),
              onLoad:       _loadContacts,
              xameContacts: widget.xameContacts,
              onCall:       (c) => _callNumber(c.primary),
              onSms:        (c) => _smsNumber(c.primary),
            ),
            // Keypad
            _KeypadTab(
              dial: _dial, dialCtrl: _dialCtrl, optionsBar: _xtOptionsBar(context), // XAMETEL_CALL_OPTIONS_V1
             
              country:     _country,
              creditsCurr: _creditsCurr,
              credits:     _credits,
              rates:       _rates,
              onDigit:     _dialInsert,
              onBackspace: _dialBackspace,
              onPickCountry: _pickCountry,
              onCall: () => _callNumber(_dial),
              onSms:  () => _smsNumber(_dial),
            ),
          ],
        )),
      ]),
    );
  }
}

// ── Credits bar ───────────────────────────────────────────────────────────────
class _CreditsBar extends StatelessWidget {
  final double credits;
  final String currency;
  final bool hidden;
  final VoidCallback onTopUp;
  final VoidCallback onToggle;
  _CreditsBar({required this.credits, required this.currency,
      required this.hidden, required this.onToggle, required this.onTopUp});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    decoration: BoxDecoration(
      color: context.xSurface,
      border: Border(bottom: BorderSide(color: context.xCard))),
    child: Row(children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color:        XameColors.accent.withOpacity(0.1),
          borderRadius: BorderRadius.circular(20),
          border:       Border.all(color: XameColors.accent.withOpacity(0.3))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.phone_in_talk_rounded,
              color: XameColors.accent, size: 14),
          SizedBox(width: 6),
          Text(hidden ? '••••••' : '$currency ${credits.toStringAsFixed(2)}',
            style: TextStyle(color: XameColors.accent,
                fontSize: 13, fontWeight: FontWeight.w700)),
          SizedBox(width: 4),
          Text('credits',
            style: TextStyle(color: context.xMuted, fontSize: 11)),
          SizedBox(width: 6),
          GestureDetector(
            onTap: onToggle,
            child: Icon(
              hidden ? Icons.visibility_off : Icons.visibility,
              color: XameColors.accent, size: 14)),
        ]),
      ),
      Spacer(),
      GestureDetector(
        onTap: onTopUp,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color:        context.xCard,
            borderRadius: BorderRadius.circular(20),
            border:       Border.all(color: context.xMuted.withValues(alpha: 0.3))),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.add_rounded, color: context.xText, size: 14),
            SizedBox(width: 4),
            Text('Top Up', style: TextStyle(
                color: context.xText, fontSize: 12,
                fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    ]),
  );
}

// ── Recents tab ───────────────────────────────────────────────────────────────
class _RecentsTab extends StatelessWidget {
  final List<_CallRecord> records;
  final bool     loading;
  final String   userId;
  final void Function(String) onCall;
  final VoidCallback onRefresh;

  const _RecentsTab({
    required this.records, required this.loading,
    required this.userId,  required this.onCall,
    required this.onRefresh});

  String _fmt(String? iso) {
    if (iso == null) return '';
    final dt   = DateTime.tryParse(iso);
    if (dt == null) return '';
    final now  = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 60)  return '${diff.inMinutes}m ago';
    if (diff.inHours   < 24)  return '${diff.inHours}h ago';
    if (diff.inDays    < 7)   return '${diff.inDays}d ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }

  String _dur(int? s) {
    if (s == null || s == 0) return '';
    if (s < 60) return '${s}s';
    return '${s ~/ 60}m ${s % 60}s';
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return Center(child: CircularProgressIndicator(
        color: XameColors.accent, strokeWidth: 1.5));
    if (records.isEmpty) return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 72, height: 72,
          decoration: BoxDecoration(shape: BoxShape.circle,
              color: context.xText.withOpacity(0.04)),
          child: Icon(Icons.call_outlined,
              color: context.xMuted.withValues(alpha: 0.5), size: 32)),
        SizedBox(height: 16),
        Text('No recent calls',
          style: TextStyle(color: context.xMuted, fontSize: 15)),
        SizedBox(height: 12),
        GestureDetector(
          onTap: onRefresh,
          child: Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 20, vertical: 8),
            decoration: BoxDecoration(
              color: context.xText.withOpacity(0.05),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.xMuted.withValues(alpha: 0.25))),
            child: Text('Refresh',
              style: TextStyle(color: context.xText.withValues(alpha: 0.54), fontSize: 13)))),
      ]),
    );

    return RefreshIndicator(
      color: XameColors.accent,
      backgroundColor: XameColors.darkSurface,
      onRefresh: () async => onRefresh(),
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: records.length,
        itemBuilder: (_, i) {
          final r        = records[i];
          final isOut    = r.callerId == userId;
          final isMissed = r.status == 'missed' && !isOut;
          final peer     = isOut ? r.recipientId : r.callerId;
          final isVideo  = r.callType == 'video';

          return ListTile(
            contentPadding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 4),
            leading: Container(
              width: 44, height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isMissed
                  ? XameColors.danger.withOpacity(0.1)
                  : XameColors.accent.withOpacity(0.08)),
              child: Icon(
                isOut
                  ? Icons.call_made_rounded
                  : isMissed
                    ? Icons.call_missed_rounded
                    : Icons.call_received_rounded,
                color: isMissed ? XameColors.danger : XameColors.accent,
                size: 20)),
            title: Text(peer, style: TextStyle(
                color: isMissed ? XameColors.danger : context.xText,
                fontSize: 14, fontWeight: FontWeight.w600),
                overflow: TextOverflow.ellipsis),
            subtitle: Row(children: [
              Icon(isVideo ? Icons.videocam_outlined : Icons.call_outlined,
                  color: XameColors.darkSurface, size: 12),
              const SizedBox(width: 4),
              Text(
                [
                  isOut ? 'Outgoing' : isMissed ? 'Missed' : 'Incoming',
                  if (r.duration != null && r.duration! > 0)
                    _dur(r.duration),
                  _fmt(r.startTime),
                ].where((s) => s.isNotEmpty).join(' · '),
                style: const TextStyle(color: Colors.white54, fontSize: 12)),
            ]),
            trailing: GestureDetector(
              onTap: () => onCall(peer),
              child: Container(
                width: 38, height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: XameColors.accent.withOpacity(0.1),
                  border: Border.all(
                      color: XameColors.accent.withOpacity(0.3))),
                child: const Icon(Icons.call_rounded,
                    color: XameColors.accent, size: 18)),
            ),
          );
        },
      ),
    );
  }
}

// ── Contacts tab ──────────────────────────────────────────────────────────────
class _ContactsTab extends StatelessWidget {
  final List<_DevContact>  contacts;
  final List<XameContact>  xameContacts;
  final bool      loading, loaded;
  final String    q;
  final void Function(String)      onQChange;
  final VoidCallback               onLoad;
  final void Function(_DevContact) onCall;
  final void Function(_DevContact) onSms;

  _ContactsTab({
    required this.contacts,  required this.loading,
    required this.loaded,    required this.q,
    required this.onQChange, required this.onLoad,
    required this.onCall,    required this.onSms,
    this.xameContacts = const [],
  });

  @override
  Widget build(BuildContext context) {
    if (!loaded && !loading) return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 72, height: 72,
          decoration: BoxDecoration(shape: BoxShape.circle,
              color: context.xText.withOpacity(0.04)),
          child: Icon(Icons.contacts_outlined,
              color: context.xMuted.withValues(alpha: 0.5), size: 32)),
        SizedBox(height: 16),
        Text('Tap to load contacts',
          style: TextStyle(color: context.xMuted, fontSize: 15)),
        SizedBox(height: 12),
        GestureDetector(
          onTap: onLoad,
          child: Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 24, vertical: 10),
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [
                context.xAccent, context.xAccent]),
              borderRadius: BorderRadius.circular(20)),
            child: const Text('Load Contacts',
              style: TextStyle(color: Colors.black,
                  fontSize: 14, fontWeight: FontWeight.w700)))),
      ]),
    );

    if (loading) return Center(child: CircularProgressIndicator(
        color: XameColors.accent, strokeWidth: 1.5));

    final fil = contacts.where((c) =>
      q.isEmpty ||
      c.name.toLowerCase().contains(q.toLowerCase()) ||
      c.phones.any((p) => p.contains(q))
    ).toList();

    // Group by first letter
    final Map<String, List<_DevContact>> grp = {};
    for (final c in fil) {
      final k = c.name.isNotEmpty
        ? c.name[0].toUpperCase() : '#';
      grp.putIfAbsent(k, () => []).add(c);
    }
    final keys = grp.keys.toList()..sort();

    return Column(children: [
      // XamePage contacts
      if (xameContacts.isNotEmpty)
        _XameContactsSection(xameContacts: xameContacts),

      // Search bar
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: TextField(
          onChanged: onQChange,
          style: TextStyle(color: context.xText, fontSize: 14),
          decoration: InputDecoration(
            hintText:  'Search contacts...',
            hintStyle: TextStyle(color: context.xMuted.withValues(alpha: 0.3)),
            prefixIcon: Icon(Icons.search,
                color: context.xMuted.withValues(alpha: 0.3), size: 18),
            filled:    true,
            fillColor: XameColors.darkSurface,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                    color: XameColors.accent, width: 1)),
            contentPadding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 10)),
        ),
      ),

      // Count
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Text('${fil.length} contact${fil.length != 1 ? "s" : ""}',
            style: TextStyle(color: context.xMuted, fontSize: 12)),
          Spacer(),
          if (fil.any((c) => c.isOnXame))
            Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color:        XameColors.accent.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border:       Border.all(
                    color: XameColors.accent.withOpacity(0.3))),
              child: Text(
                '${fil.where((c) => c.isOnXame).length} on XamePage',
                style: TextStyle(
                    color: XameColors.accent, fontSize: 11,
                    fontWeight: FontWeight.w600))),
        ]),
      ),
      SizedBox(height: 4),

      // List
      Expanded(child: fil.isEmpty
        ? Center(child: Text('No contacts found',
            style: TextStyle(color: context.xMuted)))
        : ListView.builder(
            itemCount: keys.fold<int>(
                0, (s, k) => s + 1 + (grp[k]?.length ?? 0)),
            itemBuilder: (_, idx) {
              int cur = 0;
              for (final k in keys) {
                if (idx == cur) return Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 5),
                  color: const Color(0x08FFFFFF),
                  child: Text(k, style: const TextStyle(
                      color: XameColors.accent, fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5)));
                cur++;
                for (final c in grp[k]!) {
                  if (idx == cur) return _ContactTile(
                    contact: c,
                    onCall:  () => onCall(c),
                    onSms:   () => onSms(c));
                  cur++;
                }
              }
              return const SizedBox.shrink();
            })),
    ]);
  }
}

// ── Contact tile ──────────────────────────────────────────────────────────────
class _ContactTile extends StatelessWidget {
  final _DevContact contact;
  final VoidCallback onCall, onSms;
  _ContactTile({
    required this.contact,
    required this.onCall,
    required this.onSms});

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(
        horizontal: 16, vertical: 4),
    leading: Stack(clipBehavior: Clip.none, children: [
      CircleAvatar(
        radius:          21,
        backgroundColor: XameColors.darkSurface,
        child: Text(contact.initials,
          style: TextStyle(color: XameColors.accent,
              fontSize: 14, fontWeight: FontWeight.w700))),
      if (contact.isOnXame)
        Positioned(bottom: -2, right: -2,
          child: Container(
            width: 16, height: 16,
            decoration: BoxDecoration(
              color:  XameColors.accent,
              shape:  BoxShape.circle,
              border: Border.all(color: XameColors.darkBg, width: 2)),
            child: Icon(Icons.check,
                color: Colors.black, size: 9))),
    ]),
    title: Text(contact.name,
      style: TextStyle(color: XameColors.primary,
          fontSize: 14, fontWeight: FontWeight.w600),
      overflow: TextOverflow.ellipsis),
    subtitle: Row(children: [
      Flexible(child: Text(contact.primary,
        style: TextStyle(color: Colors.white54, fontSize: 12),
        overflow: TextOverflow.ellipsis)),
      if (contact.isOnXame) ...[
        Text(' · ', style: TextStyle(color: Colors.white54)),
        Text('XamePage',
          style: TextStyle(color: XameColors.accent, fontSize: 12,
              fontWeight: FontWeight.w500)),
      ],
    ]),
    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
      if (!contact.isOnXame) _InviteButton(number: contact.primary),
      // SMS
      GestureDetector(
        onTap: onSms,
        child: Container(
          width: 36, height: 36,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: XameColors.primary.withOpacity(0.1),
            border: Border.all(color: XameColors.primary.withOpacity(0.3))),
          child: Icon(Icons.message_outlined,
              color: XameColors.primary, size: 16))),
      // Call
      GestureDetector(
        onTap: onCall,
        child: Container(
          width: 36, height: 36,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: XameColors.accent.withOpacity(0.1),
            border: Border.all(
                color: XameColors.accent.withOpacity(0.3))),
          child: Icon(Icons.call_rounded,
              color: XameColors.accent, size: 16))),
    ]),
  );
}

// ── Keypad tab ────────────────────────────────────────────────────────────────

class _XameContactsSection extends StatelessWidget {
  final List<XameContact> xameContacts;
  _XameContactsSection({required this.xameContacts});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: context.xAccent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: context.xAccent.withValues(alpha: 0.2))),
            child: Text('XamePage',
                style: TextStyle(color: context.xAccent,
                    fontSize: 11, fontWeight: FontWeight.w700))),
          SizedBox(width: 8),
          Text(
            '${xameContacts.length} contact${xameContacts.length == 1 ? "" : "s"}',
            style: TextStyle(color: context.xMuted, fontSize: 11)),
        ]),
      ),
      SizedBox(
        height: 104,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: xameContacts.length,
          separatorBuilder: (_, __) => SizedBox(width: 14),
          itemBuilder: (ctx, i) {
            final c = xameContacts[i];
            return SizedBox(width: 68,
              child: Column(children: [
                Stack(children: [
                  Container(
                    width: 56, height: 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: context.xPrimary, width: 2)),
                    child: ClipOval(child: c.profilePic != null
                        ? Image.network(c.profilePic!, fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => CircleAvatar(
                              backgroundColor: context.xSurface,
                              child: Text(
                                c.name.isNotEmpty ? c.name[0].toUpperCase() : '?',
                                style: TextStyle(color: context.xText,
                                    fontSize: 18, fontWeight: FontWeight.w700))))
                        : CircleAvatar(
                            backgroundColor: context.xSurface,
                            child: Text(
                              c.name.isNotEmpty ? c.name[0].toUpperCase() : '?',
                              style: TextStyle(color: context.xText,
                                  fontSize: 18, fontWeight: FontWeight.w700))))),
                  // Blue ring indicates XamePage user — matches main contacts screen
                ]),
                SizedBox(height: 4),
                Text(c.name,
                    style: TextStyle(color: context.xText,
                        fontSize: 10, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis, maxLines: 1,
                    textAlign: TextAlign.center),
                SizedBox(height: 4),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  GestureDetector(
                    onTap: () => ctx.go(
                        '/call/${c.id}?video=false&incoming=false'),
                    child: Container(width: 28, height: 28,
                      decoration: BoxDecoration(
                          color: context.xAccent.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: context.xAccent.withValues(alpha: 0.2))),
                      child: Icon(Icons.call_rounded,
                          color: context.xAccent, size: 14))),
                  SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => ctx.go(
                        '/call/${c.id}?video=true&incoming=false'),
                    child: Container(width: 28, height: 28,
                      decoration: BoxDecoration(
                          color: context.xSecondary.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: context.xSecondary.withValues(alpha: 0.2))),
                      child: Icon(Icons.videocam_rounded,
                          color: context.xSecondary, size: 14))),
                ]),
              ]),
            );
          },
        ),
      ),
      Divider(color: context.xMuted.withValues(alpha: 0.25), height: 1),
    ]);
  }
}

class _KeypadTab extends StatelessWidget {
  final String   dial, creditsCurr;
  final double   credits;
  final _Country country;
  final Map<String, dynamic> rates;
  final void Function(String) onDigit;
  final VoidCallback onBackspace, onPickCountry, onCall, onSms;
  final TextEditingController? dialCtrl; // DIAL_EDIT_V1
  final Widget? optionsBar; // XAMETEL_CALL_OPTIONS_V1

  _KeypadTab({
    required this.dial,         required this.country,
    required this.creditsCurr,  required this.credits,
    required this.rates,        required this.onDigit,
    required this.onBackspace,  required this.onPickCountry,
    required this.onCall,       required this.onSms, this.dialCtrl, this.optionsBar,
  });

  @override
  Widget build(BuildContext context) {
    final rateData = (rates[country.code] as Map?);
    final rate = rateData?['rate']?.toString() ?? (rates.isEmpty ? '...' : '—');

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Column(children: [
        // Country selector
        GestureDetector(
          onTap: onPickCountry,
          child: Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color:        context.xText.withOpacity(0.04),
              borderRadius: BorderRadius.circular(14),
              border:       Border.all(color: context.xMuted.withValues(alpha: 0.25))),
            child: Row(children: [
              Text(country.flag,
                  style: TextStyle(fontSize: 22)),
              SizedBox(width: 10),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(country.name,
                    style: TextStyle(color: context.xText,
                        fontSize: 14, fontWeight: FontWeight.w600)),
                  Text('${country.dial}  ·  $creditsCurr $rate/min',
                    style: TextStyle(
                        color: context.xMuted, fontSize: 11)),
                ],
              )),
              Icon(Icons.keyboard_arrow_down_rounded,
                  color: context.xMuted, size: 20),
            ]),
          ),
        ),
        SizedBox(height: 16),

        if (optionsBar != null) ...[optionsBar!, const SizedBox(height: 12)], // XAMETEL_CALL_OPTIONS_V1
        // Number display
        SizedBox(height: 60, child: Center(
          child: dialCtrl != null ? _dialField(context, dialCtrl!) : dial.isEmpty
            ? Text('Enter number',
                style: TextStyle(color: context.xMuted,
                    fontSize: 22, letterSpacing: 4, fontWeight: FontWeight.w300))
            : Text(dial, style: TextStyle(
                color: context.xText, fontSize: 28,
                fontWeight: FontWeight.w300, letterSpacing: 5),
                textAlign: TextAlign.center))),

        // Keys grid — fixed height, works on all screen sizes
        GridView.count(
          crossAxisCount:  3,
          shrinkWrap:      true,
          physics:         NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.5,
          children: [
            ...['1','2','3','4','5','6','7','8','9'].map(
              (k) => _DialKey(label: k, sub: _kSub[k] ?? '', onTap: () => onDigit(k))),
            _DialKey(label: '*',  sub: '', onTap: () => onDigit('*')),
            _DialKey(label: '0',  sub: '+', onTap: () => onDigit('0'), onLongPress: () => onDigit('+')),
            _DialKey(label: '#',  sub: '', onTap: () => onDigit('#')),
          ],
        ),

        // Backspace
        Align(
          alignment: Alignment.centerRight,
          child: GestureDetector(
            onTap: onBackspace,
            child: Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 8),
              child: Icon(Icons.backspace_outlined,
                  color: context.xMuted, size: 22))),
        ),
        SizedBox(height: 4),

        // Call + SMS row
        Row(children: [
          // SMS
          GestureDetector(
            onTap: onSms,
            child: Container(
              width: 56, height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: context.xText.withOpacity(0.05),
                border: Border.all(color: context.xMuted.withValues(alpha: 0.25))),
              child: Icon(Icons.message_outlined,
                  color: context.xText.withValues(alpha: 0.54), size: 22))),
          SizedBox(width: 16),
          // Call
          Expanded(child: GestureDetector(
            onTap: onCall,
            child: Container(
              height: 56,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(28),
                gradient: LinearGradient(colors: [
                  context.xAccent, context.xAccent,
                ])),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.call_rounded,
                      color: Colors.black, size: 22),
                  SizedBox(width: 8),
                  Text('Call',
                    style: TextStyle(color: Colors.black,
                        fontSize: 16, fontWeight: FontWeight.w800)),
                ]),
            ),
          )),

        ]),
        const SizedBox(height: 8),
      ]),
    );
  }

  static const _kSub = {
    '2':'ABC','3':'DEF','4':'GHI','5':'JKL',
    '6':'MNO','7':'PQRS','8':'TUV','9':'WXYZ',
  };
}

// ── Dial key ──────────────────────────────────────────────────────────────────
class _DialKey extends StatefulWidget {
  final String label, sub;
  final VoidCallback onTap;
  final VoidCallback? onLongPress; // DIAL_PLUS_V1
  const _DialKey({required this.label, required this.sub,
      required this.onTap, this.onLongPress});
  @override
  State<_DialKey> createState() => _DialKeyState();
}

class _DialKeyState extends State<_DialKey>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double>   _scale;

  @override
  void initState() {
    super.initState();
    _ctrl  = AnimationController(vsync: this,
        duration: Duration(milliseconds: 80));
    _scale = Tween(begin: 1.0, end: 0.9).animate(
        CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut));
  }
  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTapDown:   (_) { HapticFeedback.lightImpact(); _ctrl.forward(); },
    onTapUp:     (_) { _ctrl.reverse(); widget.onTap(); },
    onTapCancel: ()  => _ctrl.reverse(),
    onLongPress: widget.onLongPress == null ? null : () { HapticFeedback.mediumImpact(); widget.onLongPress!(); },
    child: ScaleTransition(
      scale: _scale,
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end:   Alignment.bottomRight,
            colors: [
              context.xSurface.withValues(alpha: 0.9),
              context.xCard.withValues(alpha: 0.6),
            ],
          ),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: context.xPrimary.withValues(alpha: 0.15),
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: context.xPrimary.withValues(alpha: 0.08),
              blurRadius: 12,
              spreadRadius: 0,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Column(mainAxisAlignment: MainAxisAlignment.center,
          children: [
          Text(widget.label, style: TextStyle(
              color: context.xText,
              fontSize: 28,
              fontWeight: FontWeight.w200,
              letterSpacing: 1)),
          if (widget.sub.isNotEmpty)
            Text(widget.sub, style: TextStyle(
                color: context.xPrimary.withValues(alpha: 0.7),
                fontSize: 9,
                letterSpacing: 2,
                fontWeight: FontWeight.w500)),
        ]),
      ),
    ),
  );
}

// ── Country picker ────────────────────────────────────────────────────────────
class _CountryPicker extends StatefulWidget {
  final List<_Country> countries;
  final _Country       selected;
  final void Function(_Country) onSelect;
  _CountryPicker({required this.countries, required this.selected,
      required this.onSelect});
  @override
  State<_CountryPicker> createState() => _CountryPickerState();
}

class _CountryPickerState extends State<_CountryPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final fil = widget.countries.where((c) =>
      _q.isEmpty ||
      c.name.toLowerCase().contains(_q.toLowerCase()) ||
      c.dial.contains(_q)
    ).toList();

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.75,
      child: Column(children: [
        SizedBox(height: 12),
        Container(width: 36, height: 4,
          decoration: BoxDecoration(color: context.xMuted.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(2))),
        SizedBox(height: 16),
        Text('Select Country', style: TextStyle(
            color: context.xText, fontSize: 17,
            fontWeight: FontWeight.w700)),
        SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            onChanged: (v) => setState(() => _q = v),
            style: TextStyle(color: context.xText, fontSize: 14),
            autofocus: true,
            decoration: InputDecoration(
              hintText:  'Search country or code...',
              hintStyle: TextStyle(color: context.xMuted.withValues(alpha: 0.3)),
              prefixIcon: Icon(Icons.search,
                  color: context.xMuted.withValues(alpha: 0.3), size: 18),
              filled:    true,
              fillColor: context.xBg,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                      color: XameColors.accent, width: 1)),
              contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10))),
        ),
        SizedBox(height: 8),
        Expanded(child: ListView.builder(
          itemCount: fil.length,
          itemBuilder: (_, i) {
            final c          = fil[i];
            final isSelected = c.code == widget.selected.code;
            return ListTile(
              onTap: () => widget.onSelect(c),
              leading: Text(c.flag,
                  style: TextStyle(fontSize: 24)),
              title: Text(c.name, style: TextStyle(
                  color: isSelected ? XameColors.accent : context.xText,
                  fontSize: 14,
                  fontWeight: isSelected
                    ? FontWeight.w700 : FontWeight.normal)),
              trailing: Text(c.dial, style: TextStyle(
                  color: isSelected ? XameColors.accent : XameColors.darkSurface,
                  fontSize: 13)),
              selected:      isSelected,
              selectedTileColor: XameColors.accent.withOpacity(0.05),
            );
          },
        )),
      ]),
    );
  }
}

// ── Top Up / Recharge Sheet ───────────────────────────────────────────────────
class _TopUpSheet extends StatefulWidget {
  final String   userId, serverUrl, currency;
  final void Function(double) onSuccess;
  const _TopUpSheet({
    required this.userId,   required this.serverUrl,
    required this.currency, required this.onSuccess});
  @override
  State<_TopUpSheet> createState() => _TopUpSheetState();
}

class _TopUpSheetState extends State<_TopUpSheet> {
  final _tokenCtrl  = TextEditingController(text: 'XAME-');
  final _amountCtrl  = TextEditingController();
  bool   _loading  = false;
  String? _error;
  int    _tab      = 0; // 0 = token, 1 = wallet

  @override
  void dispose() { _tokenCtrl.dispose(); _amountCtrl.dispose(); super.dispose(); }

  Future<double> _fetchWalletBalance() async {
    try {
      final r = await http.get(
        Uri.parse('${widget.serverUrl}/api/wallet/me?userId=${widget.userId}'),
        headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${(await const FlutterSecureStorage().read(key: "xame:sessionToken")) ?? ""}'},
      )
          .timeout(const Duration(seconds: 6));
      final d = jsonDecode(r.body);
      if (d['success'] == true) {
        return (d['balance'] as num?)?.toDouble() ?? 0.0;
      }
    } catch (_) {}
    return 0.0;
  }

  Future<void> _transferFromWallet() async {
    final amt = double.tryParse(_amountCtrl.text.trim());
    if (amt == null || amt <= 0) {
      setState(() => _error = 'Enter a valid amount'); return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      final r = await http.post(
        Uri.parse('${widget.serverUrl}/api/call-credits/topup'),
        headers: await _xmAuthHeaders(json: true),
        body: jsonEncode({'userId': widget.userId, 'amount': amt}),
      ).timeout(const Duration(seconds: 10));
      final d = jsonDecode(r.body);
      if (d['success'] == true) {
        widget.onSuccess((d['balance'] as num).toDouble());
      } else {
        setState(() => _error = d['message'] ?? 'Transfer failed');
      }
    } catch (_) {
      setState(() => _error = 'Network error. Try again.');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _redeemToken() async {
    final token = _tokenCtrl.text.trim().toUpperCase();
    if (token.isEmpty) {
      setState(() => _error = 'Enter a recharge token'); return;
    }
    // Validate format: XAME-XXXX-XXXX-XXXX
    final valid = RegExp(
      r'^XAME-[0-9]{4}-[0-9]{4}-[0-9]{4}$').hasMatch(token);
    if (!valid) {
      setState(() => _error = 'Invalid format. Use: XAME-XXXX-XXXX-XXXX');
      return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      final r = await http.post(
        Uri.parse('${widget.serverUrl}/api/call-credits/recharge'),
        headers: await _xmAuthHeaders(json: true),
        body: jsonEncode({'userId': widget.userId, 'token': token}),
      ).timeout(Duration(seconds: 10));
      final d = jsonDecode(r.body);
      if (d['success'] == true) {
        widget.onSuccess((d['balance'] as num).toDouble());
      } else {
        setState(() => _error = d['message'] ?? 'Redemption failed');
      }
    } catch (_) {
      setState(() => _error = 'Network error. Try again.');
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(20, 20, 20,
        MediaQuery.of(context).viewInsets.bottom + 24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      // Handle
      Container(width: 36, height: 4,
        decoration: BoxDecoration(color: context.xMuted.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(2))),
      SizedBox(height: 20),

      // Title
      Text('Top Up Credits',
        style: TextStyle(color: XameColors.primary, fontSize: 18,
            fontWeight: FontWeight.w700)),
      SizedBox(height: 6),
      Text('Add call credits to your account',
        style: TextStyle(color: context.xMuted, fontSize: 13)),
      SizedBox(height: 20),

      // Tab selector
      Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color:        context.xCard,
          borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          _TabBtn(label: '🎟 Recharge Token', selected: _tab == 0,
              onTap: () => setState(() => _tab = 0)),
          _TabBtn(label: '💳 From Wallet',    selected: _tab == 1,
              onTap: () => setState(() => _tab = 1)),
        ]),
      ),
      SizedBox(height: 20),

      if (_tab == 0) ...[
        // Token input
        Container(
          decoration: BoxDecoration(
            color:        context.xSurface,
            borderRadius: BorderRadius.circular(14),
            border:       Border.all(color: context.xMuted.withValues(alpha: 0.3))),
          child: TextField(
            controller:    _tokenCtrl,
            style: TextStyle(
              color:       context.xText,
              fontSize:    18,
              fontWeight:  FontWeight.w700,
              letterSpacing: 2),
            textCapitalization: TextCapitalization.characters,
            textAlign: TextAlign.center,
            onChanged: (v) {
              // Always keep XAME- prefix, digits only after
              String digits = v.replaceAll(RegExp(r'[^0-9]'), '');
              if (digits.length > 12) digits = digits.substring(0, 12);
              String fmt = 'XAME-';
              for (int i = 0; i < digits.length; i++) {
                if (i == 4 || i == 8) fmt += '-';
                fmt += digits[i];
              }
              if (fmt != v) {
                _tokenCtrl.value = TextEditingValue(
                  text: fmt,
                  selection: TextSelection.collapsed(offset: fmt.length));
              }
            },
            decoration: InputDecoration(
              hintText:  'XAME-0000-0000-0000',
              hintStyle: TextStyle(
                color:       context.xMuted,
                fontSize:    18,
                letterSpacing: 2),
              border:    InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 16)),
          ),
        ),
        SizedBox(height: 8),
        Text(
          'Enter your XamePage recharge token\nAvailable from authorized resellers',
          textAlign: TextAlign.center,
          style: TextStyle(color: context.xMuted, fontSize: 12, height: 1.5)),
      ] else ...[
        // Wallet balance display
        FutureBuilder<double>(
          future: _fetchWalletBalance(),
          builder: (_, snap) {
            final bal = snap.data ?? 0.0;
            return Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color:        XameColors.accent.withOpacity(0.05),
                borderRadius: BorderRadius.circular(14),
                border:       Border.all(color: XameColors.accent.withOpacity(0.2))),
              child: Row(children: [
                Icon(Icons.account_balance_wallet_outlined,
                    color: XameColors.accent, size: 28),
                SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                  Text('XamePay Wallet',
                    style: TextStyle(color: XameColors.primary,
                        fontSize: 13, fontWeight: FontWeight.w600)),
                  Text('${widget.currency} ${bal.toStringAsFixed(2)} available',
                    style: TextStyle(
                        color: XameColors.darkSurface, fontSize: 12)),
                ]),
              ]),
            );
          },
        ),
        SizedBox(height: 12),
        // Amount input
        Container(
          decoration: BoxDecoration(
            color:        context.xSurface,
            borderRadius: BorderRadius.circular(14),
            border:       Border.all(color: context.xMuted.withValues(alpha: 0.3))),
          child: TextField(
            controller:   _amountCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: TextStyle(color: XameColors.primary,
                fontSize: 22, fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
            decoration: InputDecoration(
              hintText:  '0.00',
              hintStyle: TextStyle(color: XameColors.darkCard,
                  fontSize: 22),
              prefixText: '${widget.currency} ',
              prefixStyle: TextStyle(color: XameColors.accent,
                  fontSize: 16, fontWeight: FontWeight.w600),
              border:    InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 14)),
          ),
        ),
        SizedBox(height: 8),
        Text('Amount will be deducted from your XamePay wallet',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.white38, fontSize: 11)),
      ],

      if (_error != null) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color:        XameColors.danger.withOpacity(0.1),
            borderRadius: BorderRadius.circular(10),
            border:       Border.all(color: XameColors.danger.withOpacity(0.3))),
          child: Row(children: [
            const Icon(Icons.error_outline, color: XameColors.danger, size: 16),
            const SizedBox(width: 8),
            Expanded(child: Text(_error!,
              style: const TextStyle(color: XameColors.danger, fontSize: 13))),
          ]),
        ),
      ],

      const SizedBox(height: 20),

      // Action button
      SizedBox(
        width: double.infinity, height: 52,
        child: ElevatedButton(
          onPressed: _loading ? null
            : _tab == 0 ? _redeemToken
            : _transferFromWallet,
          style: ElevatedButton.styleFrom(
            backgroundColor: XameColors.accent,
            foregroundColor: Colors.black,
            disabledBackgroundColor: XameColors.accent.withOpacity(0.3),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
            elevation: 0),
          child: _loading
            ? const SizedBox(width: 20, height: 20,
                child: CircularProgressIndicator(
                    color: Colors.black, strokeWidth: 2))
            : Text(
                _tab == 0 ? 'Redeem Token' : 'Transfer to Credits',
                style: const TextStyle(fontSize: 15,
                    fontWeight: FontWeight.w800)),
        ),
      ),
    ]),
  );
}

class _TabBtn extends StatelessWidget {
  final String label;
  final bool   selected;
  final VoidCallback onTap;
  _TabBtn({required this.label, required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) => Expanded(
    child: GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color:        selected ? XameColors.accent.withOpacity(0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border:       selected
            ? Border.all(color: XameColors.accent.withOpacity(0.4))
            : Border.all(color: Colors.transparent)),
        child: Text(label,
          textAlign: TextAlign.center,
          style: TextStyle(
            color:      selected ? context.xAccent : context.xMuted,
            fontSize:   12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.normal)),
      ),
    ),
  );
}

// DIAL_EDIT_V1: editable, selectable, copyable number display
Widget _dialField(BuildContext context, TextEditingController ctrl) {
  return TextField(
    controller: ctrl,
    keyboardType: TextInputType.none,
    showCursor: true,
    enableInteractiveSelection: true,
    textAlign: TextAlign.center,
    cursorColor: context.xAccent,
    onTapOutside: (_) {},
    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+*#]'))],
    style: TextStyle(
        color: context.xText, fontSize: 28,
        fontWeight: FontWeight.w300, letterSpacing: 5),
    decoration: InputDecoration(
      filled: false,
      isCollapsed: true,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      hintText: 'Enter number',
      hintStyle: TextStyle(
          color: context.xMuted, fontSize: 22,
          letterSpacing: 4, fontWeight: FontWeight.w300),
    ),
  );
}
