// XAME_TRANSLATE_V1
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../core/services/socket_service.dart';
import 'translate_api.dart';

const Map<String, String> kTranslateLangs = {
  'en': 'English', 'fr': 'French', 'yo': 'Yoruba', 'ha': 'Hausa',
  'ig': 'Igbo', 'pt': 'Portuguese', 'es': 'Spanish', 'ar': 'Arabic',
  'sw': 'Swahili',
};
const Map<String, String> _sttLocales = {
  'en': 'en_US', 'fr': 'fr_FR', 'yo': 'yo_NG', 'ha': 'ha_NG', 'ig': 'ig_NG',
  'pt': 'pt_BR', 'es': 'es_ES', 'ar': 'ar_SA', 'sw': 'sw_KE',
};
const Map<String, String> _ttsLocales = {
  'en': 'en-US', 'fr': 'fr-FR', 'yo': 'yo-NG', 'ha': 'ha-NG', 'ig': 'ig-NG',
  'pt': 'pt-BR', 'es': 'es-ES', 'ar': 'ar-SA', 'sw': 'sw-KE',
};

class CaptionLine {
  CaptionLine({required this.mine, required this.text, this.original, this.note});
  final bool mine;
  final String text;
  final String? original;
  final String? note;
}

class CallTranslator extends ChangeNotifier {
  CallTranslator({required this.socket, required this.peerId, required this.api});

  final SocketService socket;
  final String peerId;
  final TranslateApi api;

  final SpeechToText _stt = SpeechToText();
  final FlutterTts _tts = FlutterTts();
  StreamSubscription<Map<String, dynamic>>? _capSub;

  bool active = false;
  bool speakAloud = false;
  String speakLang = 'en';
  String readLang = 'en';
  String status = 'Off';
  final List<CaptionLine> lines = [];
  int _seq = 0;
  Timer? _restart;
  int _busy = 0;
  String _heard = '';
  bool _disposed = false;

  void init() {
    _capSub = socket.callCaption.listen(_onCaption);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _add(CaptionLine l) {
    lines.add(l);
    if (lines.length > 50) lines.removeAt(0);
    _notify();
  }

  Future<void> _onCaption(Map<String, dynamic> d) async {
    final text = (d['text'] ?? '').toString();
    if (text.isEmpty) return;
    final lang = (d['lang'] ?? 'en').toString();
    if (lang == readLang) {
      _add(CaptionLine(mine: false, text: text));
      _speak(text);
      return;
    }
    final t = await api.translate(text, lang, readLang);
    if (_disposed) return;
    if (t == null) {
      _add(CaptionLine(mine: false, text: text, note: 'not translated (${api.lastError ?? 'unknown'})'));
    } else {
      _add(CaptionLine(mine: false, text: t, original: text));
      _speak(t);
    }
  }

  Future<void> _speak(String text) async {
    if (!speakAloud) return;
    try {
      await _tts.setLanguage(_ttsLocales[readLang] ?? 'en-US');
      await _tts.speak(text);
    } catch (_) {}
  }

  Future<void> start() async {
    if (active) return;
    final ok = await _stt.initialize(onError: _onSttError, onStatus: _onSttStatus);
    if (!ok) {
      status = 'Speech recognition unavailable';
      _notify();
      return;
    }
    active = true;
    status = 'Starting…';
    _notify();
    _listen();
  }

  Future<void> stop() async {
    active = false;
    _restart?.cancel();
    status = 'Off';
    try {
      await _stt.stop();
    } catch (_) {}
    _notify();
  }

  void _scheduleListen(int ms) {
    _restart?.cancel();
    _restart = Timer(Duration(milliseconds: ms), _listen);
  }

  void _listen() {
    if (!active || _disposed || _stt.isListening) return;
    status = 'Requesting mic…';
    _notify();
    _stt.listen(
      onResult: (r) {
        if (r.recognizedWords.isNotEmpty) {
          _heard = r.recognizedWords;
          status = 'Listening… heard: $_heard';
          _notify();
        }
        if (r.finalResult) _send(r.recognizedWords);
      },
      localeId: _sttLocales[speakLang] ?? 'en_US',
      listenFor: const Duration(seconds: 60),
      pauseFor: const Duration(seconds: 2),
    );
  }

  void _onSttStatus(String s) {
    if (s == 'listening') _busy = 0;
    status = (s == 'listening' ? 'Listening…' : 'Recogniser: $s') + (_heard.isEmpty ? '' : ' · heard: $_heard');
    _notify();
    if ((s == 'done' || s == 'notListening') && active) {
      _scheduleListen(500);
    }
  }

  void _onSttError(SpeechRecognitionError e) {
    if (e.errorMsg == 'error_speech_timeout' || e.errorMsg == 'error_no_match') return;
    if (e.errorMsg == 'error_busy') {
      _busy++;
      status = 'Mic busy (retry $_busy)';
      _notify();
      _scheduleListen(1500);
      return;
    }
    if (e.permanent) {
      status = 'Mic error: ${e.errorMsg}';
      _notify();
    }
  }

  void _send(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return;
    if (text.length > 480) text = text.substring(0, 480);
    _add(CaptionLine(mine: true, text: text));
    socket.emit('call-caption', {
      'recipientId': peerId,
      'text': text,
      'lang': speakLang,
      'seq': ++_seq,
    });
  }

  void sendTyped(String raw) => _send(raw);

  void setSpeakLang(String v) {
    speakLang = v;
    _notify();
    if (active) {
      _stt.cancel().then((_) => _scheduleListen(600));
    }
  }

  void setReadLang(String v) {
    readLang = v;
    _notify();
  }

  void setSpeakAloud(bool v) {
    speakAloud = v;
    if (!v) _tts.stop();
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _restart?.cancel();
    _capSub?.cancel();
    _stt.cancel();
    _tts.stop();
    super.dispose();
  }
}
