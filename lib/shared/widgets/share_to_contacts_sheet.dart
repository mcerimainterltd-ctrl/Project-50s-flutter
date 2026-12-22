// lib/shared/widgets/share_to_contacts_sheet.dart
// XAMEPAGE_SHARE_MULTI_V1: pick one or several contacts for something shared into XamePage.
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:xamepage/features/messaging/providers/chat_provider.dart';

typedef ShareContact = ({String id, String name});

bool _isText(SharedMediaFile f) => f.type == SharedMediaType.text || f.type == SharedMediaType.url;

String _mime(SharedMediaFile f, String path) {
  final given = f.mimeType ?? '';
  if (given.isNotEmpty && given != 'application/octet-stream' && !given.endsWith('/*')) return given;
  const known = {
    'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'gif': 'image/gif', 'webp': 'image/webp',
    'mp4': 'video/mp4', 'mov': 'video/quicktime', 'pdf': 'application/pdf', 'txt': 'text/plain', 'doc': 'application/msword',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  };
  final byName = known[path.split('.').last.toLowerCase()];
  if (byName != null) return byName;
  if (f.type == SharedMediaType.image) return 'image/jpeg';
  if (f.type == SharedMediaType.video) return 'video/mp4';
  return 'application/octet-stream';
}

// Sends the shared items to each chosen chat. A failed upload is marked in that chat, as usual.
Future<void> shareToChats(WidgetRef ref, List<String> ids, List<SharedMediaFile> files) async {
  final chats = [for (final id in ids) ref.read(chatProvider(id).notifier)];
  await Future.delayed(const Duration(milliseconds: 400)); // lets each chat load its saved messages first
  for (final chat in chats) {
    for (final f in files) {
      try {
        if (f.path.trim().isEmpty) continue;
        if (_isText(f)) { await chat.sendMessage(f.path); continue; }
        final path = f.path.startsWith('file://') ? Uri.parse(f.path).toFilePath() : f.path;
        final file = File(path);
        if (await file.exists()) await chat.sendFile(file, _mime(f, path));
      } catch (e) {
        debugPrint('XamePage share to several contacts failed: $e');
      }
    }
  }
}

class ShareToContactsSheet extends StatefulWidget {
  final List<ShareContact> contacts;
  final List<SharedMediaFile> files;
  const ShareToContactsSheet({super.key, required this.contacts, required this.files});
  @override
  State<ShareToContactsSheet> createState() => _ShareToContactsSheetState();
}

class _ShareToContactsSheetState extends State<ShareToContactsSheet> {
  static const _teal = Color(0xFF00B0A0);
  final List<String> _picked = [];
  String _search = '';

  String get _preview {
    final text = widget.files.where(_isText).map((f) => f.path.trim()).join(' ');
    if (text.isNotEmpty) return text.replaceAll(RegExp(r'\s+'), ' ');
    return widget.files.length == 1 ? '1 file' : '${widget.files.length} files';
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.trim().toLowerCase();
    final shown = widget.contacts.where((c) => q.isEmpty || c.name.toLowerCase().contains(q) || c.id.contains(q)).toList();
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SafeArea(
        child: SizedBox(
          height: (media.size.height - media.viewInsets.bottom) * 0.75,
          child: Column(children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text('Share to Contact',
                  style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(_preview, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 12)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: TextField(
                onChanged: (v) => setState(() => _search = v),
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: const Color(0xFF111827),
                  hintText: 'Search contacts',
                  hintStyle: const TextStyle(color: Colors.white38),
                  prefixIcon: const Icon(Icons.search, color: Colors.white38, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                ),
              ),
            ),
            Expanded(
              child: shown.isEmpty
                  ? const Center(child: Text('No contacts found', style: TextStyle(color: Colors.white54)))
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final c = shown[i];
                        final on = _picked.contains(c.id);
                        return CheckboxListTile(
                          value: on,
                          activeColor: _teal,
                          checkColor: Colors.black,
                          onChanged: (_) => setState(() { if (on) { _picked.remove(c.id); } else { _picked.add(c.id); } }),
                          secondary: CircleAvatar(
                            backgroundColor: _teal,
                            child: Text(c.name.isNotEmpty ? c.name[0].toUpperCase() : '?',
                                style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                          ),
                          title: Text(c.name, style: const TextStyle(color: Colors.white, fontSize: 14)),
                          subtitle: Text(c.id, style: const TextStyle(color: Colors.white38, fontSize: 11)),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: _teal, foregroundColor: Colors.black, minimumSize: const Size.fromHeight(48)),
                onPressed: _picked.isEmpty ? null : () => Navigator.pop(context, List<String>.of(_picked)),
                child: Text(
                    _picked.isEmpty ? 'Choose contacts' : _picked.length == 1 ? 'Open chat' : 'Send to ${_picked.length} contacts',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
