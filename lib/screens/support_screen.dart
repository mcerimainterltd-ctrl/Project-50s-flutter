// lib/screens/support_screen.dart
// XAMEPAGE_SUPPORT_UI_V1: report a problem, add a picture, and read and answer support replies. The kinds of problem come from the server.
import 'dart:async';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class SupportStyle {
  final Color bg, card, text, muted, accent, onAccent, danger;
  const SupportStyle({required this.bg, required this.card, required this.text, required this.muted,
      required this.accent, this.onAccent = Colors.white, this.danger = const Color(0xFFEF4444)});
}

/// Everything the screens need from the app they live in.
class SupportConfig {
  final String serverUrl;
  final String app; // 'xamepage' or 'xamepay'
  final Future<Map<String, String>> Function() headers;
  final SupportStyle style;
  const SupportConfig({required this.serverUrl, required this.app, required this.headers, required this.style});
}

/// One report or message keeps the same id when it is sent again, so a weak network never makes two of it.
String _newId() {
  final r = Random.secure();
  return List.generate(24, (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[r.nextInt(36)]).join();
}

class _Reply {
  final bool ok;
  final String message;
  final Map<String, dynamic> data;
  const _Reply(this.ok, this.message, this.data);
}

Future<_Reply> _call(SupportConfig c, String path, {Map<String, String>? fields, XFile? photo}) async {
  final dio = Dio(BaseOptions(
    baseUrl: c.serverUrl,
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 60),
    validateStatus: (_) => true,
  ));
  try {
    final auth = Map<String, String>.from(await c.headers())
      ..removeWhere((k, _) => k.toLowerCase() == 'content-type');
    final options = Options(headers: auth);
    final Response<dynamic> r;
    if (fields == null) {
      r = await dio.get<dynamic>('/api/support$path', options: options);
    } else {
      final form = FormData.fromMap(<String, dynamic>{
        ...fields,
        if (photo != null) 'photo': MultipartFile.fromBytes(await photo.readAsBytes(), filename: 'photo.jpg'),
      });
      r = await dio.post<dynamic>('/api/support$path', data: form, options: options);
    }
    final body = r.data;
    if (body is! Map) return const _Reply(false, 'The server is not answering. Please try again shortly.', {});
    final data = Map<String, dynamic>.from(body);
    return _Reply(data['success'] == true, data['message']?.toString() ?? '', data);
  } catch (_) {
    return const _Reply(false, 'No connection. Check your internet and try again.', {});
  } finally {
    dio.close();
  }
}

/// How many tickets have a support reply that was not read yet. 0 when it cannot be checked.
Future<int> supportUnread(SupportConfig c) async {
  final r = await _call(c, '/tickets');
  final n = r.data['unread'];
  return r.ok && n is num ? n.toInt() : 0;
}

/// XAMEPAGE_SUPPORT_LIVE_V1: looks for new replies while a screen is in front, and again when the app is reopened.
mixin _LiveCheck<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  Timer? _timer;
  bool _checking = false, _front = true;
  Duration get checkEvery;
  Future<void> check();

  void startChecking() {
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(checkEvery, (_) => _tick());
  }

  void stopChecking() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }

  Future<void> _tick() async {
    if (_checking || !_front || !mounted || ModalRoute.of(context)?.isCurrent == false) return;
    _checking = true;
    try {
      await check();
    } finally {
      _checking = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _front = state == AppLifecycleState.resumed;
    if (_front) _tick();
  }
}

List<Map<String, dynamic>> _maps(dynamic v) =>
    v is List ? v.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList() : <Map<String, dynamic>>[];

String _when(dynamic v) {
  final d = DateTime.tryParse(v?.toString() ?? '')?.toLocal();
  if (d == null) return '';
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${m[d.month - 1]}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

String _statusText(String s) => switch (s) {
  'answered' => 'Support replied',
  'closed' => 'Closed',
  _ => 'Waiting for support',
};

AppBar _bar(SupportStyle s, String title) => AppBar(
  backgroundColor: s.bg, foregroundColor: s.text, elevation: 0,
  title: Text(title, style: TextStyle(color: s.text, fontSize: 17, fontWeight: FontWeight.w700)),
);

Widget _mainButton(SupportStyle s, String label, VoidCallback? onTap, {bool busy = false}) => SizedBox(
  width: double.infinity,
  child: ElevatedButton(
    onPressed: busy ? null : onTap,
    style: ElevatedButton.styleFrom(backgroundColor: s.accent, foregroundColor: s.onAccent,
        disabledBackgroundColor: s.accent.withValues(alpha: 0.4),
        padding: const EdgeInsets.symmetric(vertical: 14)),
    child: busy
        ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: s.onAccent))
        : Text(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
  ),
);

InputDecoration _input(SupportStyle s, String hint) => InputDecoration(
  hintText: hint, hintStyle: TextStyle(color: s.muted), filled: true, fillColor: s.card, counterStyle: TextStyle(color: s.muted),
  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
);

Future<XFile?> _pickPhoto(BuildContext context) async {
  try {
    return await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, maxHeight: 2400, imageQuality: 80);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open your photos. Check the permission in your phone settings.')));
    }
    return null;
  }
}

// ── Your tickets ──────────────────────────────────────────────────────────────
class SupportScreen extends StatefulWidget {
  final SupportConfig config;
  const SupportScreen({super.key, required this.config});
  @override
  State<SupportScreen> createState() => _SupportScreenState();
}

class _SupportScreenState extends State<SupportScreen> with WidgetsBindingObserver, _LiveCheck<SupportScreen> {
  @override
  Duration get checkEvery => const Duration(seconds: 20);
  @override
  Future<void> check() => _load(quiet: true);
  List<Map<String, dynamic>> _tickets = [];
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _load();
    startChecking();
  }

  @override
  void dispose() {
    stopChecking();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    final r = await _call(widget.config, '/tickets');
    if (!mounted || (quiet && !r.ok)) return;
    setState(() {
      _loading = false;
      _error = r.ok ? '' : (r.message.isEmpty ? 'Could not load your tickets.' : r.message);
      if (r.ok) _tickets = _maps(r.data['tickets']);
    });
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.config.style;
    return Scaffold(
      backgroundColor: s.bg,
      appBar: _bar(s, 'Get help'),
      body: SafeArea(top: false, child: RefreshIndicator(
        onRefresh: _load, color: s.accent,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            Text('Tell us what happened. We answer here, and tell you in the official XamePage chat when a reply is ready.',
                style: TextStyle(color: s.muted, fontSize: 14, height: 1.4)),
            const SizedBox(height: 16),
            _mainButton(s, 'Report a problem', () => _open(SupportNewScreen(config: widget.config))),
            const SizedBox(height: 24),
            Text('Your tickets', style: TextStyle(color: s.text, fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            if (_loading)
              Padding(padding: const EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(color: s.accent)))
            else if (_error.isNotEmpty) ...[
              Text(_error, style: TextStyle(color: s.danger, fontSize: 14)),
              Align(alignment: Alignment.centerLeft, child: TextButton(
                onPressed: () { setState(() => _loading = true); _load(); },
                child: Text('Try again', style: TextStyle(color: s.accent)))),
            ] else if (_tickets.isEmpty)
              Text('You have no tickets yet.', style: TextStyle(color: s.muted, fontSize: 14)),
            for (final t in _tickets) _row(s, t),
            const SizedBox(height: 16),
            Center(child: TextButton(
              onPressed: () => launchUrl(Uri.parse('https://xamepage.com/support'), mode: LaunchMode.externalApplication),
              child: Text('Email us instead', style: TextStyle(color: s.muted)))),
          ],
        ),
      )),
    );
  }

  Widget _row(SupportStyle s, Map<String, dynamic> t) {
    final messages = _maps(t['messages']);
    final last = messages.isEmpty ? '' : (messages.last['text']?.toString() ?? '');
    final unread = t['unread'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: s.card, borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _open(SupportTicketScreen(config: widget.config, ticket: t)),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${t['no']} · ${t['kindLabel']}', style: TextStyle(color: s.text, fontSize: 14, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(last.isEmpty ? 'Picture' : last, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: s.muted, fontSize: 13)),
                const SizedBox(height: 4),
                Text('${_statusText(t['status']?.toString() ?? '')} · ${_when(t['updatedAt'])}',
                    style: TextStyle(color: unread ? s.accent : s.muted, fontSize: 12,
                        fontWeight: unread ? FontWeight.w700 : FontWeight.w400)),
              ])),
              if (unread)
                Container(width: 10, height: 10, margin: const EdgeInsets.only(left: 10),
                    decoration: BoxDecoration(color: s.accent, shape: BoxShape.circle)),
              Icon(Icons.chevron_right, color: s.muted, size: 18),
            ]),
          ),
        ),
      ),
    );
  }
}

// ── A new report ──────────────────────────────────────────────────────────────
class SupportNewScreen extends StatefulWidget {
  final SupportConfig config;
  /// Set when the report is about one payment.
  final String txRef;
  final String about;
  const SupportNewScreen({super.key, required this.config, this.txRef = '', this.about = ''});
  @override
  State<SupportNewScreen> createState() => _SupportNewScreenState();
}

class _SupportNewScreenState extends State<SupportNewScreen> {
  final _text = TextEditingController();
  final _id = _newId();
  List<Map<String, dynamic>> _kinds = [];
  String _kind = '';
  String _error = '';
  bool _busy = false;
  XFile? _photo;

  @override
  void initState() {
    super.initState();
    if (widget.txRef.isEmpty) {
      _loadKinds();
    } else {
      _kind = 'payment';
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _loadKinds() async {
    final r = await _call(widget.config, '/options');
    if (!mounted) return;
    final kinds = _maps(r.data['kinds']);
    setState(() {
      _kinds = kinds.isNotEmpty ? kinds : [
        {'id': 'payment', 'label': 'Payment or wallet'},
        {'id': 'account', 'label': 'Account or sign-in'},
        {'id': 'other', 'label': 'Something else'},
      ];
    });
  }

  Future<void> _send() async {
    if (_busy) return;
    final text = _text.text.trim();
    if (_kind.isEmpty) { setState(() => _error = 'Choose what it is about.'); return; }
    if (text.length < 5) { setState(() => _error = 'Please describe the problem in a few words.'); return; }
    setState(() { _busy = true; _error = ''; });
    var version = '';
    try {
      final info = await PackageInfo.fromPlatform();
      version = '${info.version}+${info.buildNumber}';
    } catch (_) {}
    final r = await _call(widget.config, '/tickets', photo: _photo, fields: {
      'text': text, 'kind': _kind, 'clientId': _id, 'app': widget.config.app, 'version': version,
      if (widget.txRef.isNotEmpty) 'txRef': widget.txRef,
    });
    if (!mounted) return;
    final ticket = r.data['ticket'];
    if (r.ok && ticket is Map) {
      final t = Map<String, dynamic>.from(ticket);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sent. Your ticket number is ${t['no']}.')));
      await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
          builder: (_) => SupportTicketScreen(config: widget.config, ticket: t)));
      return;
    }
    setState(() { _busy = false; _error = r.message.isEmpty ? 'Not sent. Please try again.' : r.message; });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.config.style;
    return Scaffold(
      backgroundColor: s.bg,
      appBar: _bar(s, 'Report a problem'),
      body: SafeArea(top: false, child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.txRef.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: s.card, borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.about, style: TextStyle(color: s.text, fontSize: 14, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('Transaction No. ${widget.txRef}', style: TextStyle(color: s.muted, fontSize: 12)),
              ]),
            )
          else ...[
            Text('What is it about?', style: TextStyle(color: s.text, fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            if (_kinds.isEmpty)
              Padding(padding: const EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(color: s.accent))),
            for (final k in _kinds) _kindRow(s, k),
          ],
          const SizedBox(height: 18),
          Text('What happened?', style: TextStyle(color: s.text, fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          TextField(
            controller: _text, minLines: 5, maxLines: 10, maxLength: 3000,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: s.text, fontSize: 15),
            decoration: _input(s, widget.txRef.isNotEmpty ? 'e.g. The recipient has not received the money' : 'Tell us what you did and what you saw'),
          ),
          _PhotoRow(style: s, photo: _photo, onChanged: _busy ? null : (p) => setState(() => _photo = p)),
          const SizedBox(height: 8),
          Text('Never send your password, PIN or a code. We will not ask for them.', style: TextStyle(color: s.muted, fontSize: 12)),
          if (_error.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error, style: TextStyle(color: s.danger, fontSize: 14))),
          const SizedBox(height: 16),
          _mainButton(s, 'Send', _send, busy: _busy),
        ],
      )),
    );
  }

  Widget _kindRow(SupportStyle s, Map<String, dynamic> k) {
    final id = k['id']?.toString() ?? '', on = id == _kind, hint = k['hint']?.toString() ?? '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: s.card, borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() { _kind = id; _error = ''; }),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Icon(on ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: on ? s.accent : s.muted, size: 20),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(k['label']?.toString() ?? id, style: TextStyle(color: s.text, fontSize: 14, fontWeight: FontWeight.w600)),
                if (hint.isNotEmpty) Text(hint, style: TextStyle(color: s.muted, fontSize: 12)),
              ])),
            ]),
          ),
        ),
      ),
    );
  }
}

class _PhotoRow extends StatelessWidget {
  final SupportStyle style;
  final XFile? photo;
  final ValueChanged<XFile?>? onChanged;
  const _PhotoRow({required this.style, required this.photo, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    return Row(children: [
      Expanded(child: Align(alignment: Alignment.centerLeft, child: TextButton.icon(
        onPressed: change == null ? null : () async {
          final p = await _pickPhoto(context);
          if (p != null && context.mounted) change(p);
        },
        icon: Icon(photo == null ? Icons.add_photo_alternate_outlined : Icons.check_circle, color: style.accent, size: 20),
        label: Text(photo == null ? 'Add a picture (optional)' : 'Picture added', style: TextStyle(color: style.accent)),
      ))),
      if (photo != null)
        IconButton(tooltip: 'Remove picture', icon: Icon(Icons.close, color: style.muted, size: 20),
            onPressed: change == null ? null : () => change(null)),
    ]);
  }
}

// ── One ticket ────────────────────────────────────────────────────────────────
class SupportTicketScreen extends StatefulWidget {
  final SupportConfig config;
  final Map<String, dynamic> ticket;
  const SupportTicketScreen({super.key, required this.config, required this.ticket});
  @override
  State<SupportTicketScreen> createState() => _SupportTicketScreenState();
}

class _SupportTicketScreenState extends State<SupportTicketScreen> with WidgetsBindingObserver, _LiveCheck<SupportTicketScreen> {
  @override
  Duration get checkEvery => const Duration(seconds: 8);
  @override
  Future<void> check() => _refresh();

  final _text = TextEditingController();
  final _scroll = ScrollController();
  late Map<String, dynamic> _t = widget.ticket;
  String _id = _newId();
  String _error = '';
  bool _busy = false;
  XFile? _photo;

  @override
  void initState() {
    super.initState();
    if (_t['unread'] == true) _call(widget.config, '/tickets/${_t['no']}/read', fields: const {'read': '1'});
    startChecking();
    _refresh();
    _toEnd();
  }

  /// Shows the newest message.
  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients) {
      _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  });

  @override
  void dispose() {
    stopChecking();
    _scroll.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final r = await _call(widget.config, '/tickets/${_t['no']}');
    final ticket = r.data['ticket'];
    if (!mounted || !r.ok || ticket is! Map) return;
    final t = Map<String, dynamic>.from(ticket);
    final had = _maps(_t['messages']).length, has = _maps(t['messages']).length;
    if (has < had) return; // an answer that left before our own message arrived
    if (has > had || t['status'] != _t['status']) {
      setState(() => _t = t);
      if (has > had) _toEnd();
    }
    if (t['unread'] == true) await _call(widget.config, '/tickets/${t['no']}/read', fields: const {'read': '1'});
  }

  Future<void> _send() async {
    if (_busy) return;
    final text = _text.text.trim();
    if (text.isEmpty && _photo == null) { setState(() => _error = 'Write a message first.'); return; }
    setState(() { _busy = true; _error = ''; });
    final r = await _call(widget.config, '/tickets/${_t['no']}/messages', photo: _photo, fields: {'text': text, 'clientId': _id});
    if (!mounted) return;
    final ticket = r.data['ticket'];
    setState(() {
      _busy = false;
      if (r.ok && ticket is Map) {
        _t = Map<String, dynamic>.from(ticket);
        _text.clear(); _photo = null; _id = _newId();
        _toEnd();
      } else {
        _error = r.message.isEmpty ? 'Not sent. Please try again.' : r.message;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.config.style;
    final closed = _t['status'] == 'closed';
    return Scaffold(
      backgroundColor: s.bg,
      appBar: _bar(s, 'Ticket ${_t['no']}'),
      body: SafeArea(top: false, child: Column(children: [
        Expanded(child: RefreshIndicator(
          onRefresh: _refresh, color: s.accent,
          child: ListView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              Text('${_t['kindLabel']} · ${_statusText(_t['status']?.toString() ?? '')}', style: TextStyle(color: s.muted, fontSize: 13)),
              const SizedBox(height: 12),
              for (final m in _maps(_t['messages'])) _bubble(s, m),
            ],
          ),
        )),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (closed)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('This ticket is closed. Writing here opens it again.', style: TextStyle(color: s.muted, fontSize: 12))),
            if (_error.isNotEmpty)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error, style: TextStyle(color: s.danger, fontSize: 13))),
            TextField(
              controller: _text, minLines: 1, maxLines: 5, maxLength: 3000,
              textCapitalization: TextCapitalization.sentences,
              style: TextStyle(color: s.text, fontSize: 15),
              decoration: _input(s, 'Write a message').copyWith(counterText: ''),
            ),
            _PhotoRow(style: s, photo: _photo, onChanged: _busy ? null : (p) => setState(() => _photo = p)),
            _mainButton(s, 'Send', _send, busy: _busy),
          ]),
        ),
      ])),
    );
  }

  Widget _bubble(SupportStyle s, Map<String, dynamic> m) {
    final staff = m['from'] == 'staff', text = m['text']?.toString() ?? '', photo = m['photo']?.toString() ?? '';
    return Align(
      alignment: staff ? Alignment.centerLeft : Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: staff ? s.accent.withValues(alpha: 0.16) : s.card, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${staff ? 'Support' : 'You'} · ${_when(m['at'])}', style: TextStyle(color: s.muted, fontSize: 11)),
          if (text.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4),
              child: SelectableText(text, style: TextStyle(color: s.text, fontSize: 14, height: 1.4))),
          if (photo.startsWith('https://')) Padding(padding: const EdgeInsets.only(top: 8),
              child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(photo, height: 200, fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Text('Picture could not be shown', style: TextStyle(color: s.muted, fontSize: 12))))),
        ]),
      ),
    );
  }
}
