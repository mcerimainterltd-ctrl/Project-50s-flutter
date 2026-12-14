import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../../../core/theme/app_theme.dart';

// XAMETEL_NUMBERS_UI_V1: own a personal XameTel number. Countries, prices and availability come from the server.
class XameTelNumbersScreen extends StatefulWidget {
  final String serverUrl;
  final Map<String, dynamic> config;
  const XameTelNumbersScreen({super.key, required this.serverUrl, required this.config});

  @override
  State<XameTelNumbersScreen> createState() => _XameTelNumbersScreenState();
}

class _XameTelNumbersScreenState extends State<XameTelNumbersScreen> {
  List<Map<String, dynamic>> _owned = [];
  List<Map<String, dynamic>> _results = [];
  String _country = 'US';
  num? _price;
  bool _loading = false;
  bool _buying = false;
  String _msg = '';
  final TextEditingController _area = TextEditingController();

  Map get _personal => (widget.config['personal'] as Map?) ?? const {};
  List get _countries => (_personal['countries'] as List?) ?? const [];

  List<Map<String, dynamic>> _maps(dynamic v) =>
      ((v as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();

  @override
  void initState() {
    super.initState();
    _owned = _maps(_personal['owns']);
    _loadMine();
  }

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  Future<Map<String, String>> _headers() async {
    final t = await const FlutterSecureStorage().read(key: 'xame:sessionToken');
    return {'Content-Type': 'application/json', if (t != null && t.isNotEmpty) 'Authorization': 'Bearer $t'};
  }

  Future<void> _loadMine() async {
    try {
      final r = await http.get(Uri.parse('${widget.serverUrl}/api/xametel/numbers/mine'), headers: await _headers())
          .timeout(const Duration(seconds: 10));
      final d = jsonDecode(r.body);
      if (d is Map && d['success'] == true && mounted) setState(() => _owned = _maps(d['numbers']));
    } catch (_) {}
  }

  Future<void> _search() async {
    setState(() { _loading = true; _msg = ''; _results = []; });
    try {
      final area = _area.text.replaceAll(RegExp(r'\D'), '');
      final uri = Uri.parse('${widget.serverUrl}/api/xametel/numbers/search')
          .replace(queryParameters: {'country': _country, if (area.length == 3) 'areaCode': area});
      final r = await http.get(uri, headers: await _headers()).timeout(const Duration(seconds: 15));
      final d = jsonDecode(r.body);
      if (!mounted) return;
      if (d is Map && d['success'] == true) {
        setState(() {
          _price = d['price'] as num?;
          _results = _maps(d['numbers']);
          if (_results.isEmpty) _msg = 'No numbers found. Try another area code.';
        });
      } else {
        setState(() => _msg = (d is Map ? d['message'] : null)?.toString() ?? 'Could not search right now.');
      }
    } catch (_) {
      if (mounted) setState(() => _msg = 'Could not search right now.');
    }
    if (mounted) setState(() => _loading = false);
  }

  String _requestId() {
    final r = Random.secure();
    return List.generate(24, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  Future<void> _buy(Map<String, dynamic> n) async {
    final phone = (n['phoneNumber'] ?? '').toString();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Buy this number?'),
        content: Text('$phone\n\nNGN ${_price ?? '-'} per month from your call credits. It renews monthly while your balance allows.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Buy')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() { _buying = true; _msg = ''; });
    try {
      final r = await http.post(
        Uri.parse('${widget.serverUrl}/api/xametel/numbers/buy'),
        headers: await _headers(),
        body: jsonEncode({'country': _country, 'phoneNumber': phone, 'requestId': _requestId()}),
      ).timeout(const Duration(seconds: 40));
      final d = jsonDecode(r.body);
      if (!mounted) return;
      if (d is Map && d['success'] == true) {
        setState(() { _results = []; _msg = 'Done. $phone is now your XameTel number.'; });
        await _loadMine();
      } else {
        setState(() => _msg = (d is Map ? d['message'] : null)?.toString() ?? 'That number could not be bought.');
      }
    } catch (_) {
      if (mounted) setState(() => _msg = 'Network problem. Reopen this screen to check before trying again.');
    }
    if (mounted) setState(() => _buying = false);
  }

  String _date(dynamic v) {
    final d = DateTime.tryParse((v ?? '').toString());
    if (d == null) return '-';
    final l = d.toLocal();
    return '${l.day}/${l.month}/${l.year}';
  }

  Widget _ownedCard(Map<String, dynamic> l) {
    final degraded = l['degraded'] == true;
    final grace = l['graceUntil'] != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: context.xCard, borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Your number', style: TextStyle(color: context.xMuted, fontSize: 12)),
        const SizedBox(height: 6),
        Text((l['phoneNumber'] ?? '').toString(),
            style: TextStyle(color: context.xText, fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 1)),
        const SizedBox(height: 6),
        Text('${l['countryCode'] ?? ''} · renews ${_date(l['renewsAt'])}', style: TextStyle(color: context.xMuted, fontSize: 13)),
        if (grace) Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text('Renewal unpaid. Top up your credits before ${_date(l['graceUntil'])} to keep this number.',
              style: const TextStyle(color: Colors.orangeAccent, fontSize: 13)),
        ),
        if (degraded) const Padding(
          padding: EdgeInsets.only(top: 10),
          child: Text('This number is having problems. Use the General caller ID until it is fixed.',
              style: TextStyle(color: Colors.redAccent, fontSize: 13)),
        ),
        const SizedBox(height: 10),
        Text('Calls show this number when Caller ID is set to Personal, and calls to it ring in XamePage.',
            style: TextStyle(color: context.xMuted, fontSize: 12)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final owned = _owned.where((l) => l['status'] == 'owned' || l['status'] == 'pending').toList();
    final canBuy = _personal['canBuy'] == true;
    return Scaffold(
      backgroundColor: context.xBg,
      appBar: AppBar(
        backgroundColor: context.xBg,
        elevation: 0,
        iconTheme: IconThemeData(color: context.xText),
        title: Text('Your XameTel number', style: TextStyle(color: context.xText, fontSize: 17, fontWeight: FontWeight.w700)),
      ),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          ...owned.map(_ownedCard),
          if (owned.isEmpty && !canBuy)
            Text('Personal numbers are not available on your account yet.', style: TextStyle(color: context.xMuted, fontSize: 14)),
          if (owned.isEmpty && canBuy) ...[
            Text('Choose a country', style: TextStyle(color: context.xMuted, fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: _countries.whereType<Map>().map((c) {
              final code = (c['code'] ?? '').toString();
              final available = c['available'] == true;
              final hint = (c['hint'] ?? '').toString();
              return ChoiceChip(
                label: Text('${c['label'] ?? code}${!available && hint.isNotEmpty ? ' · $hint' : ''}'),
                selected: _country == code,
                onSelected: available ? (_) => setState(() { _country = code; _results = []; _msg = ''; }) : null,
              );
            }).toList()),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: TextField(
                controller: _area,
                keyboardType: TextInputType.number,
                maxLength: 3,
                style: TextStyle(color: context.xText),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: 'Area code (optional), e.g. 415',
                  hintStyle: TextStyle(color: context.xMuted),
                ),
              )),
              const SizedBox(width: 10),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: context.xAccent, foregroundColor: Colors.black),
                onPressed: _loading ? null : _search,
                child: Text(_loading ? 'Searching…' : 'Search'),
              ),
            ]),
            if (_price != null) Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('NGN $_price per month', style: TextStyle(color: context.xMuted, fontSize: 12)),
            ),
            const SizedBox(height: 8),
            ..._results.map((n) => ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text((n['phoneNumber'] ?? '').toString(), style: TextStyle(color: context.xText, fontWeight: FontWeight.w600)),
              subtitle: Text([n['locality'], n['region']].where((x) => x != null && x.toString().isNotEmpty).join(', '),
                  style: TextStyle(color: context.xMuted, fontSize: 12)),
              trailing: TextButton(
                onPressed: _buying ? null : () => _buy(n),
                child: Text(_buying ? '…' : 'Buy', style: TextStyle(color: context.xAccent, fontWeight: FontWeight.w700)),
              ),
            )),
          ],
          if (_msg.isNotEmpty) Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Text(_msg, style: TextStyle(color: context.xText.withOpacity(0.8), fontSize: 13)),
          ),
        ]),
      ),
    );
  }
}
