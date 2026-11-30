// XAME_TRANSLATE_V1
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/socket_service.dart';
import 'call_translator.dart';
import 'translate_api.dart';
import 'translate_gate.dart';

class TranslateOverlay {
  static OverlayEntry? _entry;
  static CallTranslator? _translator;

  static void attach(
      BuildContext context, WidgetRef ref, String peerId, String? myId) {
    if (!translateEnabledFor(myId)) return;
    detach();
    final t = CallTranslator(
      socket: ref.read(socketServiceProvider),
      peerId: peerId,
      api: TranslateApi(),
    )..init();
    _translator = t;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_translator != t || !context.mounted) return;
      final overlay = Overlay.maybeOf(context);
      if (overlay == null) return;
      final entry = OverlayEntry(builder: (_) => _TranslateLayer(translator: t));
      _entry = entry;
      overlay.insert(entry);
    });
  }

  static void detach() {
    _entry?.remove();
    _entry = null;
    _translator?.dispose();
    _translator = null;
  }
}

class _TranslateLayer extends StatefulWidget {
  const _TranslateLayer({required this.translator});
  final CallTranslator translator;

  @override
  State<_TranslateLayer> createState() => _TranslateLayerState();
}

class _TranslateLayerState extends State<_TranslateLayer> {
  bool _open = false;
  final TextEditingController _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.translator;
    final top = MediaQuery.of(context).padding.top + 8;
    return ListenableBuilder(
      listenable: t,
      builder: (context, _) => Stack(children: [
        Positioned(top: top, right: 8, child: _pill(t)),
        if (_open) Positioned(top: top + 46, right: 8, child: _settings(t)),
        if (t.lines.isNotEmpty)
          Positioned(left: 12, right: 12, bottom: 250, child: _captions(t)),
      ]),
    );
  }

  Widget _pill(CallTranslator t) => Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: t.active ? const Color(0xCC1B8A5A) : const Color(0xCC000000),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.translate, color: Colors.white, size: 18),
              const SizedBox(width: 6),
              Text(t.active ? 'Translate: on' : 'Translate',
                  style: const TextStyle(color: Colors.white, fontSize: 13)),
            ]),
          ),
        ),
      );

  Widget _label(String s) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Text(s, style: const TextStyle(color: Colors.white70, fontSize: 12)),
      );

  Widget _langDrop(String value, void Function(String) onPick) => Wrap(
        spacing: 6,
        runSpacing: 2,
        children: [
          for (final e in kTranslateLangs.entries)
            ChoiceChip(
              label: Text(e.value),
              labelStyle: const TextStyle(color: Colors.white, fontSize: 12),
              backgroundColor: const Color(0xFF2A2A2A),
              selectedColor: const Color(0xFF1B8A5A),
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              selected: e.key == value,
              onSelected: (_) => onPick(e.key),
            ),
        ],
      );

  Widget _settings(CallTranslator t) => Material(
        type: MaterialType.transparency,
        child: Container(
          width: 260,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xE6000000),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Each person sets their own languages.',
                  style: TextStyle(color: Colors.white54, fontSize: 11)),
              const SizedBox(height: 8),
              _label('I speak'),
              _langDrop(t.speakLang, t.setSpeakLang),
              const SizedBox(height: 8),
              _label('Translate what they say into'),
              _langDrop(t.readLang, t.setReadLang),
              Row(children: [
                const Expanded(
                  child: Text('Speak translation aloud',
                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                ),
                Switch(value: t.speakAloud, onChanged: t.setSpeakAloud),
              ]),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _typed,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                    decoration: const InputDecoration(
                      hintText: 'Type to translate…',
                      hintStyle: TextStyle(color: Colors.white38, fontSize: 13),
                      isDense: true,
                    ),
                    onSubmitted: (v) {
                      t.sendTyped(v);
                      _typed.clear();
                    },
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.send, color: Colors.white),
                  onPressed: () {
                    t.sendTyped(_typed.text);
                    _typed.clear();
                  },
                ),
              ]),
              Text(t.status,
                  style: const TextStyle(color: Colors.white54, fontSize: 11)),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => t.active ? t.stop() : t.start(),
                  child: Text(t.active ? 'Stop' : 'Start'),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _captions(CallTranslator t) {
    final recent =
        t.lines.length > 6 ? t.lines.sublist(t.lines.length - 6) : t.lines;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xB3000000),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final l in recent)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${l.mine ? 'You' : 'Them'}: ${l.text}',
                      style: TextStyle(
                        color: l.mine ? Colors.white60 : Colors.white,
                        fontSize: 14,
                      ),
                    ),
                    if (l.original != null)
                      Text(l.original!,
                          style: const TextStyle(color: Colors.white38, fontSize: 11)),
                    if (l.note != null)
                      Text(l.note!,
                          style: const TextStyle(color: Colors.orange, fontSize: 11)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
