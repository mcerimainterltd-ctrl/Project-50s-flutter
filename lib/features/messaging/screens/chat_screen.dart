import 'dart:io' as dart_io;
import 'dart:async';
import 'package:flutter/material.dart';
import '../../gallery/screens/my_gallery_engine.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/voice_service.dart';
import '../../../core/services/translation_service.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';
import 'package:uuid/uuid.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/socket_service.dart';
import '../../../core/services/webrtc_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/message.dart';
import '../../contacts/providers/contacts_provider.dart';
import '../../contacts/screens/contacts_screen.dart';
import '../providers/chat_provider.dart';
import '../widgets/message_bubble.dart';

class ChatScreen extends ConsumerStatefulWidget {
  final String userId;
  const ChatScreen({super.key, required this.userId, this.sharedFiles});
  final List<dynamic>? sharedFiles;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _msgCtrl      = TextEditingController();
  final _picker       = ImagePicker();
  bool  _showAttach   = false;
  Timer? _typingTimer;
  XameMessage? _replyTo;
  final Set<String> _selected = {};
  bool _selectMode = false;

  @override
  void initState() {
    super.initState();
    // Set active ID — mirrors: ACTIVE_ID = id
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(activeChatIdProvider.notifier).state = widget.userId;
      ref.read(chatProvider(widget.userId).notifier).markAllSeen();
      ref.read(contactsProvider.notifier).markRead(widget.userId);
      // Request per-contact history via socket.
      // Auto-scroll is driven by the chat-provider listener below,
      // including cached messages already present when this screen opens.
      ref.read(socketServiceProvider).emitGetChatHistory(widget.userId);

      // Files received through Android/iOS share sheet are handed to this
      // chat as sharedFiles.  The old flow opened the chat but never sent
      // those files.
      if (widget.sharedFiles != null && widget.sharedFiles!.isNotEmpty) {
        Future.delayed(const Duration(milliseconds: 300), _sendSharedFiles);
      }
    });
  }


  Future<void> _sendSharedFiles() async {
    final files = widget.sharedFiles;
    if (files == null || files.isEmpty) return;

    for (final shared in files) {
      try {
        final path = shared.path as String?;
        if (path == null || path.isEmpty) continue;

        // XAMEPAGE_SHARE_TEXT_V1: text and links are not files; put them in the message box to check and send.
        final kind = (shared.type as Enum).name;
        if (kind == 'text' || kind == 'url') {
          if (!mounted) return;
          setState(() {
            _msgCtrl.value = TextEditingValue(text: path, selection: TextSelection.collapsed(offset: path.length));
          });
          continue;
        }

        // receive_sharing_intent normally supplies an absolute local path.
        // Also tolerate file:// paths.
        final filePath = path.startsWith('file://')
            ? Uri.parse(path).toFilePath()
            : path;

        final file = dart_io.File(filePath);
        if (!await file.exists()) {
          debugPrint('XamePage share: file does not exist: $filePath');
          continue;
        }

        String mime = '';
        try {
          mime = (shared.mimeType as String?) ?? '';
        } catch (_) {}

        if (mime.isEmpty) {
          final lower = filePath.toLowerCase();
          if (lower.endsWith('.jpg') ||
              lower.endsWith('.jpeg')) {
            mime = 'image/jpeg';
          } else if (lower.endsWith('.png')) {
            mime = 'image/png';
          } else if (lower.endsWith('.gif')) {
            mime = 'image/gif';
          } else if (lower.endsWith('.webp')) {
            mime = 'image/webp';
          } else if (lower.endsWith('.mp4')) {
            mime = 'video/mp4';
          } else if (lower.endsWith('.mov')) {
            mime = 'video/quicktime';
          } else if (lower.endsWith('.pdf')) {
            mime = 'application/pdf';
          } else if (lower.endsWith('.doc')) {
            mime = 'application/msword';
          } else if (lower.endsWith('.docx')) {
            mime = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
          } else if (lower.endsWith('.txt')) {
            mime = 'text/plain';
          } else {
            mime = 'application/octet-stream';
          }
        }

        // Shared images/videos can arrive with a generic MIME type; resolve it.
        if (mime.isEmpty ||
            mime == 'application/octet-stream' ||
            mime.endsWith('/*')) {
          final lp = filePath.toLowerCase();
          String kind = '';
          try {
            kind = shared.type.toString().toLowerCase();
          } catch (_) {}
          if (lp.endsWith('.png')) {
            mime = 'image/png';
          } else if (lp.endsWith('.gif')) {
            mime = 'image/gif';
          } else if (lp.endsWith('.webp')) {
            mime = 'image/webp';
          } else if (lp.endsWith('.jpg') || lp.endsWith('.jpeg')) {
            mime = 'image/jpeg';
          } else if (lp.endsWith('.mp4')) {
            mime = 'video/mp4';
          } else if (lp.endsWith('.mov')) {
            mime = 'video/quicktime';
          } else if (kind.contains('image')) {
            mime = 'image/jpeg';
          } else if (kind.contains('video')) {
            mime = 'video/mp4';
          }
        }

        await ref.read(chatProvider(widget.userId).notifier)
            .sendFile(file, mime);
      } catch (e, st) {
        debugPrint('XamePage share send error: $e');
        debugPrint('$st');
      }
    }


  }

  @override
  void dispose() {
    ref.read(activeChatIdProvider.notifier).state = null;
    _msgCtrl.dispose();
    _typingTimer?.cancel();
    super.dispose();
  }

  // Mirrors: typing indicator logic in chat.js
  void _onTextChanged(String v) {
    if (v.isNotEmpty) {
      _typingTimer?.cancel();
      ref.read(socketServiceProvider).emitTyping(widget.userId);
      _typingTimer = Timer(const Duration(seconds: 3), () {
        ref.read(socketServiceProvider).emitStopTyping(widget.userId);
      });
    }
  }

  Future<void> _sendVoiceNote(String filePath) async {
    final file = dart_io.File(filePath);
    if (!await file.exists()) return;
    await ref.read(chatProvider(widget.userId).notifier)
        .sendFile(file, 'audio/aac');
  }

  Future<void> _send() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty) return;
    _msgCtrl.clear();
    _typingTimer?.cancel();
    ref.read(socketServiceProvider).emitStopTyping(widget.userId);

    await ref.read(chatProvider(widget.userId).notifier).sendMessage(
      text,
      replyToId:   _replyTo?.id,
      replyToText: _replyTo?.text,
    );
    setState(() => _replyTo = null);

  }

  Future<void> _pickVideo() async {
    final file = await _picker.pickVideo(source: ImageSource.gallery);
    if (file == null) return;
    setState(() => _showAttach = false);
    final ext = file.path.split('.').last.toLowerCase();
    const mimeByExt = {
      'mp4': 'video/mp4',
      'webm': 'video/webm',
      'ogg': 'video/ogg',
      'mov': 'video/quicktime',
      'mkv': 'video/x-matroska',
      'avi': 'video/x-msvideo',
      '3gp': 'video/3gpp',
    };
    final mime = mimeByExt[ext] ?? 'video/mp4';

    await ref.read(chatProvider(widget.userId).notifier)
        .sendFile(dart_io.File(file.path), mime);

  }

  Future<void> _pickImage() async {
    final assets = await AssetPicker.pickAssets(
      context,
      pickerConfig: const AssetPickerConfig(
        requestType: RequestType.image,
        maxAssets: 30,
      ),
    );
    if (assets == null || assets.isEmpty) return;
    setState(() => _showAttach = false);
    final isAlbum = assets.length > 1;
    final albumId = isAlbum ? const Uuid().v4() : null;
    for (var i = 0; i < assets.length; i++) {
      final file = await assets[i].originFile;
      if (file == null) continue;
      await ref.read(chatProvider(widget.userId).notifier).sendFile(
        file, 'image/jpeg',
        albumId:    isAlbum ? albumId : null,
        albumIndex: isAlbum ? i : null,
        albumTotal: isAlbum ? assets.length : null,
      );
    }

  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: false,
      );

      if (result == null || result.files.isEmpty) return;

      final picked = result.files.single;
      final path = picked.path;
      if (path == null || path.isEmpty) return;

      setState(() => _showAttach = false);

      final ext = picked.extension?.toLowerCase() ?? '';
      const mimeByExt = {
        'pdf':  'application/pdf',
        'doc':  'application/msword',
        'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'xls':  'application/vnd.ms-excel',
        'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'ppt':  'application/vnd.ms-powerpoint',
        'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
        'txt':  'text/plain',
        'csv':  'text/csv',
        'zip':  'application/zip',
        'rar':  'application/vnd.rar',
        '7z':   'application/x-7z-compressed',
        'mp3':  'audio/mpeg',
        'aac':  'audio/aac',
        'wav':  'audio/wav',
        'ogg':  'audio/ogg',
        'm4a':  'audio/x-m4a',
        'mp4':  'video/mp4',
        'mov':  'video/quicktime',
        'mkv':  'video/x-matroska',
        'avi':  'video/x-msvideo',
        '3gp':  'video/3gpp',
      };

      final mime = mimeByExt[ext] ?? 'application/octet-stream';

      await ref.read(chatProvider(widget.userId).notifier)
          .sendFile(dart_io.File(path), mime);


    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Unable to open file picker: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  void _enterSelectMode(String msgId) {
    setState(() { _selectMode = true; _selected.add(msgId); });
  }

  void _exitSelectMode() {
    setState(() { _selectMode = false; _selected.clear(); });
  }

  void _toggleSelect(String msgId) {
    setState(() {
      if (_selected.contains(msgId)) {
        _selected.remove(msgId);
        if (_selected.isEmpty) _exitSelectMode();
      } else {
        _selected.add(msgId);
      }
    });
  }

  Future<void> _deleteSelected({bool forEveryone = false}) async {
    await ref.read(chatProvider(widget.userId).notifier)
      .deleteMessages(_selected.toList(), deleteForEveryone: forEveryone);
    _exitSelectMode();
  }

  void _copySelected(List<XameMessage> messages) {
    final texts = messages
      .where((m) => _selected.contains(m.id))
      .map((m) => m.text.isNotEmpty ? m.text : '[Attachment]')
      .join('\n\n');
    Clipboard.setData(ClipboardData(text: texts));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Messages copied!'), backgroundColor: XameColors.darkCard));
    _exitSelectMode();
  }

  Future<void> _forwardSelected() async {
    if (_selected.isEmpty) return;

    final contacts = ref.read(contactsProvider).valueOrNull ?? [];
    if (contacts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No contacts available')),
      );
      return;
    }

    final selectedRecipients = <String>{};

    final recipientIds = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XameColors.darkCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        String query = '';

        return StatefulBuilder(
          builder: (context, setSheetState) {
            final filtered = contacts.where((c) {
              if (c.id == widget.userId) return false;
              if (query.trim().isEmpty) return true;

              final q = query.trim().toLowerCase();
              return c.name.toLowerCase().contains(q) ||
                  c.id.toLowerCase().contains(q);
            }).toList();

            return SafeArea(
              child: SizedBox(
                height: MediaQuery.of(context).size.height * 0.78,
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Forward to',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            '${selectedRecipients.length} selected',
                            style: TextStyle(
                              color: context.xMuted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: TextField(
                        onChanged: (value) {
                          setSheetState(() => query = value);
                        },
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          hintText: 'Search contacts...',
                          hintStyle: TextStyle(color: context.xMuted),
                          prefixIcon: Icon(
                            Icons.search,
                            color: context.xMuted,
                          ),
                          filled: true,
                          fillColor: XameColors.darkSurface,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(
                                'No contacts found',
                                style: TextStyle(color: context.xMuted),
                              ),
                            )
                          : ListView.builder(
                              itemCount: filtered.length,
                              itemBuilder: (_, index) {
                                final contact = filtered[index];
                                final selected =
                                    selectedRecipients.contains(contact.id);

                                return ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor:
                                        XameColors.primary.withValues(alpha: 0.15),
                                    backgroundImage:
                                        contact.profilePic != null &&
                                                contact.profilePic!.isNotEmpty &&
                                                !contact.isProfilePicHidden
                                            ? CachedNetworkImageProvider(
                                                contact.profilePic!,
                                              )
                                            : null,
                                    child: contact.profilePic == null ||
                                            contact.profilePic!.isEmpty ||
                                            contact.isProfilePicHidden
                                        ? Text(
                                            contact.name.isNotEmpty
                                                ? contact.name[0].toUpperCase()
                                                : '?',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          )
                                        : null,
                                  ),
                                  title: Text(
                                    contact.name,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  subtitle: Text(
                                    contact.id,
                                    style: TextStyle(color: context.xMuted),
                                  ),
                                  trailing: Icon(
                                    selected
                                        ? Icons.check_circle
                                        : Icons.radio_button_unchecked,
                                    color: selected
                                        ? XameColors.primary
                                        : context.xMuted,
                                  ),
                                  onTap: () {
                                    setSheetState(() {
                                      if (selected) {
                                        selectedRecipients.remove(contact.id);
                                      } else {
                                        selectedRecipients.add(contact.id);
                                      }
                                    });
                                  },
                                );
                              },
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: selectedRecipients.isEmpty
                              ? null
                              : () => Navigator.pop(
                                    sheetContext,
                                    selectedRecipients.toList(),
                                  ),
                          icon: const Icon(Icons.forward_rounded),
                          label: Text(
                            selectedRecipients.isEmpty
                                ? 'Select contacts'
                                : 'Forward to ${selectedRecipients.length}',
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    if (recipientIds == null || recipientIds.isEmpty || !mounted) return;

    ref.read(chatProvider(widget.userId).notifier).forwardMessages(
          _selected.toList(),
          recipientIds,
        );

    final count = _selected.length;
    _exitSelectMode();

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$count ${count == 1 ? 'message' : 'messages'} forwarded',
        ),
        backgroundColor: XameColors.darkCard,
      ),
    );
  }

  void _showDeleteMenu(List<XameMessage> messages) {
    final hasSent = messages.any((m) =>
      _selected.contains(m.id) && m.direction == MessageDirection.sent);
    showModalBottomSheet(
      context: context, backgroundColor: XameColors.darkCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(height: 8),
        Container(width: 36, height: 4,
          decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
        const SizedBox(height: 8),
        ListTile(leading: const Icon(Icons.copy, color: Colors.white70),
          title: const Text('Copy', style: TextStyle(color: Colors.white)),
          onTap: () { Navigator.pop(context); _copySelected(messages); }),
        ListTile(leading: const Icon(Icons.delete_outline, color: Colors.white70),
          title: Text('Delete for me (${_selected.length})',
            style: const TextStyle(color: Colors.white)),
          onTap: () { Navigator.pop(context); _deleteSelected(); }),
        if (hasSent)
          ListTile(leading: const Icon(Icons.delete_forever, color: XameColors.danger),
            title: Text('Delete for everyone (${_selected.length})',
              style: const TextStyle(color: XameColors.danger)),
            onTap: () { Navigator.pop(context); _deleteSelected(forEveryone: true); }),
        const SizedBox(height: 8),
      ])),
    );
  }

  @override
  Widget build(BuildContext context) {
    final messages  = ref.watch(chatProvider(widget.userId));
    final contacts  = ref.watch(contactsProvider).valueOrNull ?? [];
    final contact   = contacts.where((c) => c.id == widget.userId).firstOrNull;
    final isTyping  = ref.watch(typingProvider).contains(widget.userId);
    final self      = ref.watch(currentUserProvider);

    return Scaffold(
      backgroundColor: XameColors.darkBg,
      appBar: _buildAppBar(contact, isTyping, messages),
      body: Column(children: [
        _IncomingCallBanner(contactId: widget.userId),
        Expanded(
          child: GestureDetector(
            onTap: () {
              FocusScope.of(context).unfocus();
              if (_selectMode) _exitSelectMode();
            },
            child: messages.isEmpty
              ? _EmptyChat(name: contact?.name ?? widget.userId)
              : _MessageList(
                  messages:    messages,
                  selfId:      self?.xameId ?? '',
                  selected:    _selected,
                  selectMode:  _selectMode,
                  onLongPress: (msg) {
                    if (_selectMode) { _toggleSelect(msg.id); return; }
                    _showBubbleMenu(msg, messages);
                  },
                  onTap: (msg) {
                    if (_selectMode) _toggleSelect(msg.id);
                  },
                ),
          ),
        ),
        // Reply preview
        if (_replyTo != null) _ReplyPreview(
          message: _replyTo!,
          onCancel: () => setState(() => _replyTo = null),
        ),
        // Attachment panel
        if (_showAttach) _AttachPanel(
          onImage:    _pickImage,
          onVideo:    _pickVideo,
          onFile:     _pickFile,
          onCamera:   () async {
            final file = await _picker.pickImage(source: ImageSource.camera, imageQuality: 85);
            if (file == null) return;
            setState(() => _showAttach = false);
            await ref.read(chatProvider(widget.userId).notifier)
              .sendFile(dart_io.File(file.path), 'image/jpeg');

          },
          onDismiss: () => setState(() => _showAttach = false),
        ),
        // Recording indicator — sits above composer
        Consumer(builder: (_, ref, __) {
          final voice = ref.watch(voiceProvider);
          if (voice.recordState != VoiceRecordState.recording) {
            return const SizedBox.shrink();
          }
          final secs = voice.recordDuration.inSeconds;
          final m = (secs ~/ 60).toString().padLeft(2, '0');
          final s = (secs % 60).toString().padLeft(2, '0');
          final dur = '$m:$s';
          return Container(
            color: Colors.red.withValues(alpha: 0.1),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(children: [
              const Icon(Icons.circle, color: Colors.red, size: 10),
              const SizedBox(width: 8),
              Text('Recording $dur',
                style: const TextStyle(color: Colors.red, fontSize: 13,
                    fontWeight: FontWeight.w500)),
              const Spacer(),
              const Text('Release to send · Slide to cancel',
                style: TextStyle(color: Colors.white38, fontSize: 11)),
            ]),
          );
        }),
        widget.userId == '058000000001'
            ? Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                color: XameColors.darkSurface,
                child: const SafeArea(
                  top: false,
                  child: Text(
                    'Official updates. Replies are off.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                ),
              )
            :
        _Composer(
          controller: _msgCtrl,
          onChanged:  _onTextChanged,
          onSend:     _send,
          onAttach:   () => setState(() => _showAttach = !_showAttach),
          onVoiceNote: _sendVoiceNote,
        ),
      ]),
    );
  }

  PreferredSizeWidget _buildAppBar(
    ContactModel? contact, bool isTyping, List<XameMessage> messages) {
    if (_selectMode) {
      return AppBar(
        backgroundColor: XameColors.darkSurface,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.white),
          onPressed: _exitSelectMode),
        title: Text('${_selected.length} selected',
          style: const TextStyle(color: Colors.white, fontSize: 16)),
        actions: [
          IconButton(
            icon: const Icon(Icons.forward_rounded, color: Colors.white70),
            tooltip: 'Forward',
            onPressed: _forwardSelected,
          ),
          IconButton(
            icon: const Icon(Icons.copy, color: Colors.white70),
            tooltip: 'Copy',
            onPressed: () => _copySelected(messages),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.white70),
            tooltip: 'Delete',
            onPressed: () => _showDeleteMenu(messages),
          ),
        ],
      );
    }

    return AppBar(
      backgroundColor: XameColors.darkBg,
      elevation: 0,
      leadingWidth: 40,
      leading: IconButton(
        icon: const Icon(Icons.arrow_back_ios, color: Colors.white, size: 20),
        onPressed: () => context.go('/contacts')),
      title: GestureDetector(
        onTap: () => Navigator.push(context, MaterialPageRoute(
          builder: (_) => MyGalleryViewer(items: const [], initialIndex: 0))),
        child: Row(children: [
          GestureDetector(
            onTap: () {
              final pic = contact?.isProfilePicHidden == true ? null : contact?.profilePic;
              if (pic == null || pic.isEmpty) return;
              showDialog(context: context, builder: (_) => Dialog(
                backgroundColor: Colors.black,
                insetPadding: EdgeInsets.zero,
                child: GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: SizedBox.expand(
                    child: InteractiveViewer(
                      child: Center(child: CachedNetworkImage(
                        imageUrl: pic,
                        fit: BoxFit.contain,
                      )),
                    ),
                  ),
                ),
              ));
            },
            child: XameAvatar(
              name:       contact?.name ?? widget.userId,
              profilePic: contact?.isProfilePicHidden == true ? null : contact?.profilePic,
              size:       36,
              isOnline:   contact?.isOnline ?? false,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(contact?.name ?? widget.userId,
              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
              maxLines: 1, overflow: TextOverflow.ellipsis),
            GestureDetector(
              onTap: () {
                Clipboard.setData(ClipboardData(text: widget.userId));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Xame-ID copied!'), duration: Duration(seconds: 2)));
              },
              child: Text(widget.userId,
                style: const TextStyle(color: XameColors.accent, fontSize: 11)),
            ),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: isTyping
                        ? 'typing...'
                        : (contact?.isOnline == true ? 'online' : 'offline'),
                    style: TextStyle(
                      color: isTyping
                          ? XameColors.accent
                          : (contact?.isOnline == true ? XameColors.accent : Colors.white38),
                      fontStyle: isTyping ? FontStyle.italic : FontStyle.normal,
                    ),
                  ),
                  // HEADER_STATUS_V1: personal status beside presence, hidden while typing
                  if (!isTyping && '${contact?.personalStatusEmoji ?? ''} ${contact?.personalStatusMessage ?? ''}'.trim().isNotEmpty)
                    TextSpan(
                      text: ' · ' + '${contact?.personalStatusEmoji ?? ''} ${contact?.personalStatusMessage ?? ''}'.trim(),
                      style: const TextStyle(color: Colors.white54, fontStyle: FontStyle.normal),
                    ),
                ],
              ),
              style: const TextStyle(fontSize: 12),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ])),
        ]),
      ),
      actions: [
        IconButton(
          icon: const Icon(Icons.call_outlined, color: Colors.white70),
          onPressed: () => context.go('/call/${widget.userId}?video=false')),
        IconButton(
          icon: const Icon(Icons.videocam_outlined, color: Colors.white70),
          onPressed: () => context.go('/call/${widget.userId}?video=true')),
        IconButton(
          icon: const Icon(Icons.more_vert, color: Colors.white70),
          onPressed: () => _showChatMenu()),
      ],
    );
  }

  void _showChatMenu() {
    showModalBottomSheet(
      context: context, backgroundColor: XameColors.darkCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(height: 8),
        Container(width: 36, height: 4,
          decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
        const SizedBox(height: 8),
        ListTile(leading: const Icon(Icons.search, color: Colors.white70),
          title: const Text('Search', style: TextStyle(color: Colors.white)),
          onTap: () => Navigator.pop(context)),
        ListTile(leading: const Icon(Icons.edit_outlined, color: Colors.white70),
          title: const Text('Edit Contact', style: TextStyle(color: Colors.white)),
          onTap: () { Navigator.pop(context); _showEditContact(); }),
        ListTile(leading: const Icon(Icons.person_remove_outlined, color: Colors.redAccent),
          title: const Text('Delete Contact', style: TextStyle(color: Colors.redAccent)),
          onTap: () { Navigator.pop(context); _showDeleteContact(); }),
        ListTile(leading: const Icon(Icons.block, color: Colors.white70),
          title: const Text('Block Contact', style: TextStyle(color: Colors.white)),
          onTap: () { Navigator.pop(context); _showBlockContact(); }),
        ListTile(leading: const Icon(Icons.delete_outline, color: XameColors.danger),
          title: const Text('Clear Chat', style: TextStyle(color: XameColors.danger)),
          onTap: () {
            Navigator.pop(context);
            ref.read(chatProvider(widget.userId).notifier).deleteMessages(
              ref.read(chatProvider(widget.userId)).map((m) => m.id).toList());
          }),
        const SizedBox(height: 8),
      ])),
    );
  }

  void _showEditContact() {
    final contact = ref.read(contactsProvider).valueOrNull
        ?.firstWhere((c) => c.id == widget.userId,
            orElse: () => ContactModel(id: widget.userId, name: widget.userId));
    final ctrl = TextEditingController(text: contact?.name ?? '');
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Edit Contact',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'Display name',
            hintStyle: const TextStyle(color: Colors.white38),
            filled: true, fillColor: const Color(0xFF0D1117),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.white38))),
          TextButton(
            onPressed: () async {
              final newName = ctrl.text.trim();
              if (newName.isEmpty) return;
              final self = ref.read(currentUserProvider);
              if (self == null) return;
              await ref.read(contactsProvider.notifier)
                  .renameContact(self.xameId, widget.userId, newName);
              if (mounted) Navigator.pop(context);
            },
            child: const Text('Save',
                style: TextStyle(color: XameColors.primary,
                    fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }

  void _showBlockContact() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Block Contact',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
        content: const Text('They will not be able to message or call you, and will not be told. They are also removed from your contacts.',
            style: TextStyle(color: Colors.white54)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.white38))),
          TextButton(
            onPressed: () async {
              final self = ref.read(currentUserProvider);
              if (self == null) return;
              final ok = await ref.read(contactsProvider.notifier)
                  .blockContact(self.xameId, widget.userId);
              if (!mounted) return;
              Navigator.pop(context);
              if (ok) {
                context.go('/contacts');
              } else {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Could not block. Please try again.'),
                  backgroundColor: Colors.redAccent));
              }
            },
            child: const Text('Block',
                style: TextStyle(color: Colors.redAccent,
                    fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }

  void _showDeleteContact() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Delete Contact',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
        content: const Text('Remove this contact? Chat history will remain.',
            style: TextStyle(color: Colors.white54)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.white38))),
          TextButton(
            onPressed: () async {
              final self = ref.read(currentUserProvider);
              if (self == null) return;
              await ref.read(contactsProvider.notifier)
                  .removeContact(self.xameId, widget.userId);
              if (mounted) {
                Navigator.pop(context);
                context.go('/contacts');
              }
            },
            child: const Text('Delete',
                style: TextStyle(color: Colors.redAccent,
                    fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }

  // EDIT_MESSAGE_UI_V1: edit own text message (server enforces ownership and the 15-minute window)
  void _showEditMessage(XameMessage msg) {
    final ctrl = TextEditingController(text: msg.text);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Edit message',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          minLines: 1,
          maxLines: 6,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: XameColors.primary)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.white38))),
          TextButton(
            onPressed: () {
              final t = ctrl.text.trim();
              Navigator.pop(context);
              if (t.isEmpty || t == msg.text) return;
              ref.read(chatProvider(widget.userId).notifier).editMessage(msg.id, t);
            },
            child: const Text('Save',
                style: TextStyle(color: XameColors.primary, fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }

  void _showBubbleMenu(XameMessage msg, List<XameMessage> messages) {
    showModalBottomSheet(
      context: context, backgroundColor: XameColors.darkCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(height: 8),
        Container(width: 36, height: 4,
          decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
        const SizedBox(height: 8),
        if (msg.text.isNotEmpty)
          ListTile(leading: const Icon(Icons.reply, color: Colors.white70),
            title: const Text('Reply', style: TextStyle(color: Colors.white)),
            onTap: () { Navigator.pop(context); setState(() => _replyTo = msg); }),
        if (msg.text.isNotEmpty)
          ListTile(leading: const Icon(Icons.copy, color: Colors.white70),
            title: const Text('Copy', style: TextStyle(color: Colors.white)),
            onTap: () {
              Navigator.pop(context);
              Clipboard.setData(ClipboardData(text: msg.text));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Copied!'), backgroundColor: XameColors.darkCard));
            }),
        if (msg.text.isNotEmpty)
          ListTile(
            leading: const Text('🌍', style: TextStyle(fontSize: 18)),
            title: const Text('Translate', style: TextStyle(color: Colors.white)),
            onTap: () {
              Navigator.pop(context);
              showTranslateSheet(context, ref, msg.text);
            }),
        if (msg.status == 'failed' && msg.localPath != null)
          ListTile(
            leading: const Icon(Icons.refresh, color: Colors.orangeAccent),
            title: const Text(
              'Retry upload',
              style: TextStyle(color: Colors.white),
            ),
            onTap: () async {
              Navigator.pop(context);

              final file = File(msg.localPath!);

              if (!await file.exists()) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Original file is no longer available.'),
                  ),
                );
                return;
              }

              await ref
                  .read(chatProvider(widget.userId).notifier)
                  .retryFile(msg, file);
            },
          ),

        if (msg.direction == MessageDirection.sent &&
            msg.type == MessageType.text &&
            msg.text.isNotEmpty && !msg.isDeleted && msg.fileUrl == null &&
            DateTime.now().millisecondsSinceEpoch - msg.ts < 14 * 60 * 1000)
          ListTile(leading: const Icon(Icons.edit_outlined, color: Colors.white70),
            title: const Text('Edit', style: TextStyle(color: Colors.white)),
            onTap: () { Navigator.pop(context); _showEditMessage(msg); }),
        ListTile(leading: const Icon(Icons.select_all, color: Colors.white70),
          title: const Text('Select', style: TextStyle(color: Colors.white)),
          onTap: () { Navigator.pop(context); _enterSelectMode(msg.id); }),
        ListTile(leading: const Icon(Icons.delete_outline, color: XameColors.danger),
          title: const Text('Delete', style: TextStyle(color: XameColors.danger)),
          onTap: () {
            Navigator.pop(context);
            setState(() { _selected.add(msg.id); _selectMode = true; });
            _showDeleteMenu(messages);
          }),
        const SizedBox(height: 8),
      ])),
    );
  }
}

// ── Incoming call banner ─────────────────────────────────────────────────────
class _IncomingCallBanner extends ConsumerStatefulWidget {
  final String contactId;

  const _IncomingCallBanner({required this.contactId});

  @override
  ConsumerState<_IncomingCallBanner> createState() =>
      _IncomingCallBannerState();
}

class _IncomingCallBannerState
    extends ConsumerState<_IncomingCallBanner> {
  IncomingCallData? _call;
  final List<StreamSubscription> _subs = [];

  @override
  void initState() {
    super.initState();

    final socket = ref.read(socketServiceProvider);

    _subs.add(socket.incomingCall.listen((call) {
      if (mounted) {
        setState(() => _call = call);
      }
    }));

    _subs.add(socket.callEnded.listen((_) {
      if (mounted) setState(() => _call = null);
    }));

    _subs.add(socket.callRejected.listen((_) {
      if (mounted) setState(() => _call = null);
    }));
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      sub.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_call == null) return const SizedBox.shrink();

    final call = _call!;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: XameColors.primary.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: XameColors.primary.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        children: [
          Icon(
            call.callType == "video" ? Icons.videocam : Icons.call,
            color: XameColors.primary,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  call.callType == "video"
                      ? 'Incoming video call'
                      : 'Incoming call',
                  style: TextStyle(
                    color: context.xText,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                Text(
                  call.callerId,
                  style: TextStyle(
                    color: context.xMuted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () {
              setState(() => _call = null);
              context.push('/incoming-call');
            },
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: XameColors.primary,
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Text(
                'Answer',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () {
              ref
                  .read(webRTCServiceProvider)
                  .rejectCall();
              setState(() => _call = null);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: XameColors.danger.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                'Decline',
                style: TextStyle(
                  color: XameColors.danger,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Message list ──────────────────────────────────────────────────────────
class _MessageList extends StatelessWidget {
  final List<XameMessage>    messages;
  final String               selfId;
  final Set<String>          selected;
  final bool                 selectMode;
  final Function(XameMessage) onLongPress;
  final Function(XameMessage) onTap;

  const _MessageList({
    required this.messages,
    required this.selfId,     required this.selected,
    required this.selectMode, required this.onLongPress,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // Group by day — mirrors dayLabel() logic
    return ListView.builder(
      reverse:      true,
      padding:      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount:    messages.length,
      itemBuilder: (ctx, i) {
        final msgIndex = messages.length - 1 - i;
        final msg      = messages[msgIndex];
        final next     = msgIndex > 0 ? messages[msgIndex - 1] : null;

        // In the reversed list, the day separator belongs after
        // the oldest message for that day.
        final showDay = next == null ||
          !_sameDay(DateTime.fromMillisecondsSinceEpoch(msg.ts),
                    DateTime.fromMillisecondsSinceEpoch(next.ts));

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showDay) _DaySeparator(ts: msg.ts),
            MessageBubble(
            message:     msg,
            isSelf:      msg.direction == MessageDirection.sent,
            isSelected:  selected.contains(msg.id),
            allMessages: messages,
            onLongPress: () => onLongPress(msg),
            onTap:       () => onTap(msg),
          ),
        ]);
      },
    );
  }

  bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;
}

class _DaySeparator extends StatelessWidget {
  final int ts;
  const _DaySeparator({required this.ts});

  String get _label {
    final dt  = DateTime.fromMillisecondsSinceEpoch(ts);
    final now = DateTime.now();
    final diff = DateTime.utc(now.year, now.month, now.day)
        .difference(DateTime.utc(dt.year, dt.month, dt.day)).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return '${dt.day}/${dt.month}/${dt.year}';
  }

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: XameColors.darkCard, borderRadius: BorderRadius.circular(12)),
      child: Text(_label, style: const TextStyle(color: Colors.white38, fontSize: 11)),
    ),
  );
}

class _EmptyChat extends StatelessWidget {
  final String name;
  const _EmptyChat({required this.name});
  @override
  Widget build(BuildContext context) => Center(
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: XameColors.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20)),
        child: const Icon(Icons.chat_bubble_outline_rounded, color: XameColors.primary, size: 40)),
      const SizedBox(height: 16),
      Text('Start a conversation with $name',
        style: const TextStyle(color: Colors.white38, fontSize: 14),
        textAlign: TextAlign.center),
    ]),
  );
}

// ── Reply preview bar ─────────────────────────────────────────────────────
class _ReplyPreview extends StatelessWidget {
  final XameMessage message;
  final VoidCallback onCancel;
  const _ReplyPreview({required this.message, required this.onCancel});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
    decoration: BoxDecoration(
      color: XameColors.darkCard,
      border: Border(left: BorderSide(color: XameColors.primary, width: 3))),
    child: Row(children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Replying to', style: TextStyle(color: XameColors.primary, fontSize: 11)),
        const SizedBox(height: 2),
        Text(message.text.isNotEmpty ? message.text : '📎 Attachment',
          style: const TextStyle(color: Colors.white54, fontSize: 13),
          maxLines: 1, overflow: TextOverflow.ellipsis),
      ])),
      IconButton(icon: const Icon(Icons.close, color: Colors.white38, size: 18), onPressed: onCancel),
    ]),
  );
}

// ── Attachment panel ──────────────────────────────────────────────────────
class _AttachPanel extends StatelessWidget {
  final VoidCallback onImage, onFile, onCamera, onVideo, onDismiss;
  const _AttachPanel({required this.onImage, required this.onFile,
    required this.onCamera, required this.onVideo, required this.onDismiss});

  @override
  Widget build(BuildContext context) => Container(
    color: XameColors.darkSurface,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
      _AttachBtn(icon: Icons.photo_library_outlined, label: 'Image',  onTap: onImage, color: XameColors.primary),
      _AttachBtn(icon: Icons.videocam_outlined,      label: 'Video',  onTap: onVideo, color: const Color(0xFF7C3AED)),
      _AttachBtn(icon: Icons.camera_alt_outlined,    label: 'Camera', onTap: onCamera, color: XameColors.secondary),
      _AttachBtn(icon: Icons.insert_drive_file_outlined, label: 'File', onTap: onFile, color: XameColors.accent),
    ]),
  );
}

class _AttachBtn extends StatelessWidget {
  final IconData icon; final String label;
  final VoidCallback onTap; final Color color;
  const _AttachBtn({required this.icon, required this.label, required this.onTap, required this.color});

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Column(children: [
      Container(
        width: 52, height: 52,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(16)),
        child: Icon(icon, color: color, size: 24)),
      const SizedBox(height: 6),
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
    ]),
  );
}

// ── Composer ──────────────────────────────────────────────────────────────
class _Composer extends StatefulWidget {
  final TextEditingController controller;
  final Function(String) onChanged;
  final VoidCallback onSend, onAttach;
  final Function(String)? onVoiceNote;
  const _Composer({required this.controller, required this.onChanged,
    required this.onSend, required this.onAttach, this.onVoiceNote});

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(() {
      final has = widget.controller.text.trim().isNotEmpty;
      if (has != _hasText) setState(() => _hasText = has);
    });
  }

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
    decoration: BoxDecoration(
      color: XameColors.darkSurface,
      border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.06))),
    ),
    child: SafeArea(top: false, child: Row(children: [
      IconButton(
        icon: const Icon(Icons.attach_file_rounded, color: Colors.white54),
        onPressed: widget.onAttach),
      Expanded(
        child: TextField(
          controller:   widget.controller,
          onChanged:    widget.onChanged,
          onSubmitted:  (_) => widget.onSend(),
          maxLines:     5,
          minLines:     1,
          style:        const TextStyle(color: Colors.white, fontSize: 15),
          decoration: InputDecoration(
            hintText:    'Message...',
            hintStyle:   const TextStyle(color: Colors.white30),
            filled:      true,
            fillColor:   XameColors.darkCard,
            border:      OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          ),
        ),
      ),
      const SizedBox(width: 6),

      // STT button — mic to text
      Consumer(builder: (_, ref, __) {
        final voice   = ref.watch(voiceProvider);
        final notifier = ref.read(voiceProvider.notifier);
        return GestureDetector(
          onTap: () async {
            if (voice.isSpeechListening) {
              await notifier.stopListening();
            } else {
              await notifier.startListening((text) {
                widget.controller.text = text;
                widget.onChanged(text);
              });
            }
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: 38, height: 38,
            decoration: BoxDecoration(
              color: voice.isSpeechListening
                  ? Colors.red.withValues(alpha: 0.2)
                  : Colors.transparent,
              shape: BoxShape.circle,
            ),
            child: Icon(
              voice.isSpeechListening
                  ? Icons.mic : Icons.mic_none_rounded,
              color: voice.isSpeechListening
                  ? Colors.red : Colors.white38,
              size: 22),
          ),
        );
      }),

      const SizedBox(width: 4),

      // Send or voice note button
      Consumer(builder: (_, ref, __) {
        final voice    = ref.watch(voiceProvider);
        final notifier = ref.read(voiceProvider.notifier);

        if (_hasText) {
          return GestureDetector(
            onTap: widget.onSend,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 42, height: 42,
              decoration: const BoxDecoration(
                color: XameColors.primary, shape: BoxShape.circle),
              child: const Icon(Icons.send_rounded,
                  color: Colors.black, size: 20),
            ),
          );
        }

        // Voice note button — hold to record
        return GestureDetector(
          onLongPressStart: (_) async {
            await notifier.startRecording();
          },
          onLongPressEnd: (_) async {
            final path = await notifier.stopRecording();
            if (path != null) {
              widget.onVoiceNote?.call(path);
              notifier.reset();
            }
          },
          onLongPressCancel: () => notifier.cancelRecording(),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: 42, height: 42,
            decoration: BoxDecoration(
              color: voice.recordState == VoiceRecordState.recording
                  ? Colors.red : XameColors.primary,
              shape: BoxShape.circle,
            ),
            child: Icon(
              voice.recordState == VoiceRecordState.recording
                  ? Icons.stop_rounded : Icons.mic_rounded,
              color: Colors.black, size: 22),
          ),
        );
      }),
    ])),
  );
}

// dart:io import alias to avoid conflict with File widget
