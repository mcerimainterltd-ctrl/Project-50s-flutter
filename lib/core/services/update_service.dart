import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config/constants.dart';

class UpdateService {
  static final _dio = Dio(BaseOptions(
    baseUrl:        AppConstants.serverUrl,
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
  ));

  static const _buildKey = 'xamepage_update_asked_build_v1';
  static const _untilKey = 'xamepage_update_ask_after_v1';

  // XAMEPAGE_UPDATE_FIX_V1: compares with the build really installed. People who installed from Google Play are only ever sent to Google Play.
  static Future<void> checkForUpdate(BuildContext context) async {
    try {
      final info     = await PackageInfo.fromPlatform();
      final mine     = int.tryParse(info.buildNumber) ?? 0;
      if (mine <= 0) return;
      final fromPlay = Platform.isAndroid && info.installerStore == 'com.android.vending';
      final res  = await _dio.get('/api/app/version', queryParameters: {'build': mine, 'source': fromPlay ? 'play' : 'direct'});
      final data = res.data as Map<String, dynamic>;
      if (data['success'] != true) return;

      final serverBuild = (data[fromPlay ? 'playBuild' : 'buildNumber'] as num?)?.toInt() ?? 0;
      final forceUpdate = data['forceUpdate'] as bool? ?? false;
      final downloadUrl = data['downloadUrl'] as String? ?? '';
      final ipaUrl      = data['ipaUrl']      as String? ?? '';
      final changelog   = data['changelog']   as String? ?? 'Bug fixes and improvements.';
      final version     = data['version']     as String? ?? '';
      final effectiveUrl = fromPlay
          ? 'https://play.google.com/store/apps/details?id=${info.packageName}'
          : Platform.isIOS ? ipaUrl : downloadUrl;

      if (serverBuild <= mine || !effectiveUrl.startsWith('https://')) return;
      final prefs = await SharedPreferences.getInstance();
      if (!forceUpdate && prefs.getInt(_buildKey) == serverBuild &&
          DateTime.now().millisecondsSinceEpoch < (prefs.getInt(_untilKey) ?? 0)) return;
      if (!context.mounted) return;

      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => _UpdateDialog(
          version:     version,
          changelog:   changelog,
          downloadUrl: effectiveUrl,
          forceUpdate: forceUpdate,
          fromPlay:    fromPlay,
        ),
      );
      // Closed with Later, so ask again tomorrow, or sooner if there is a newer build
      await prefs.setInt(_buildKey, serverBuild);
      await prefs.setInt(_untilKey, DateTime.now().add(const Duration(hours: 24)).millisecondsSinceEpoch);
    } catch (_) {}
  }
}

class _UpdateDialog extends StatelessWidget {
  final String version, changelog, downloadUrl;
  final bool   forceUpdate, fromPlay;
  const _UpdateDialog({
    required this.version,
    required this.changelog,
    required this.downloadUrl,
    required this.forceUpdate,
    required this.fromPlay,
  });

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !forceUpdate,
      child: AlertDialog(
        backgroundColor: const Color(0xFF111827),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFF00B0A0).withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.system_update_rounded,
              color: Color(0xFF00B0A0), size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Update Available',
                style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
              if (version.isNotEmpty)
                Text('Version $version',
                  style: const TextStyle(color: Color(0xFF00B0A0), fontSize: 12)),
            ]),
          ),
        ]),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0D1117),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(changelog,
              style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 13, height: 1.5)),
          ),
          if (forceUpdate) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFEF4444).withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFEF4444).withOpacity(0.3)),
              ),
              child: const Row(children: [
                Icon(Icons.warning_amber_rounded, color: Color(0xFFEF4444), size: 14),
                SizedBox(width: 6),
                Expanded(child: Text('This update is required to continue using XamePage.',
                  style: TextStyle(color: Color(0xFFEF4444), fontSize: 11))),
              ]),
            ),
          ],
        ]),
        actions: [
          if (!forceUpdate)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Later', style: TextStyle(color: Color(0xFF6B7280))),
            ),
          ElevatedButton.icon(
            onPressed: () async {
              final uri = Uri.parse(downloadUrl);
              if (!forceUpdate) Navigator.pop(context);
              try { await launchUrl(uri, mode: LaunchMode.externalApplication); } catch (_) {}
            },
            icon: Icon(fromPlay ? Icons.shop_rounded : Icons.download_rounded, size: 16),
            label: const Text('Update'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF00B0A0),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );
  }
}
