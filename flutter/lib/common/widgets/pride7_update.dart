// Not in upstream RustDesk. pride7 turns the official update check off (see
// CHECK_OFFICIAL_UPDATES in src/common.rs), so it asks its own GitHub releases
// instead, and only when the user clicks "Check for updates".
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;
import 'package:url_launcher/url_launcher_string.dart';

/// The release this build belongs to. Bump it with every pride7 release.
const String kPride7Release = 'v1.5.5-pride7.7';
const String kPride7ReleasesPage =
    'https://github.com/pride7/rustdesk/releases/latest';
const String _latestReleaseApi =
    'https://api.github.com/repos/pride7/rustdesk/releases/latest';

/// [major, minor, patch, pride7 number] of a tag like v1.5.5-pride7.6.
List<int>? _releaseOrder(String tag) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)-pride7\.(\d+)$').firstMatch(tag);
  if (m == null) return null;
  return [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
}

// Release notes are Markdown; show them as plain text.
String _plainText(String markdown) => markdown
    .replaceAll('\r\n', '\n')
    .split('\n')
    .map((l) => l.replaceFirst(RegExp(r'^#+\s*'), ''))
    .join('\n')
    .replaceAll('**', '')
    .replaceAll('`', '')
    .trim();

bool _isNewer(String tag, String than) {
  final a = _releaseOrder(tag);
  final b = _releaseOrder(than);
  if (a == null || b == null) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

Future<void> checkPride7Update(OverlayDialogManager dialogManager) async {
  dialogManager.showLoading(translate('Checking for updates...'));
  String? tag;
  String notes = '';
  String page = kPride7ReleasesPage;
  try {
    final resp = await http.get(Uri.parse(_latestReleaseApi),
        // GitHub refuses API requests without a User-Agent.
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'RustDesk-pride7',
        });
    if (resp.statusCode == 200) {
      final body = json.decode(utf8.decode(resp.bodyBytes));
      tag = body['tag_name'] as String?;
      notes = (body['body'] as String?) ?? '';
      page = (body['html_url'] as String?) ?? page;
    } else {
      debugPrint('pride7 update check: HTTP ${resp.statusCode}');
    }
  } catch (e) {
    debugPrint('pride7 update check failed: $e');
  }
  dialogManager.dismissAll();

  final newer = tag != null && _isNewer(tag, kPride7Release);
  dialogManager.show((setState, close, context) {
    final String title;
    final Widget content;
    if (tag == null) {
      title = translate('Failed to check for updates');
      content = Text(translate('Please try later'));
    } else if (newer) {
      title = '${translate('New version available')}: $tag';
      content = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: SingleChildScrollView(
          child: SelectionArea(child: Text(_plainText(notes))),
        ),
      );
    } else {
      title = translate('You are using the latest version');
      content = Text(kPride7Release);
    }
    return CustomAlertDialog(
      title: Text(title),
      content: content,
      actions: [
        if (newer) dialogButton('Cancel', onPressed: close, isOutline: true),
        if (newer)
          dialogButton('Download', onPressed: () {
            close();
            launchUrlString(page, mode: LaunchMode.externalApplication);
          })
        else
          dialogButton('OK', onPressed: close),
      ],
      onSubmit: close,
      onCancel: close,
    );
  });
}

/// The pride7 release and a "Check for updates" button, for the About pages.
class Pride7UpdateRow extends StatelessWidget {
  const Pride7UpdateRow({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SelectionArea(child: Text('pride7: $kPride7Release')),
        const SizedBox(width: 12),
        TextButton(
          onPressed: () => checkPride7Update(gFFI.dialogManager),
          child: Text(translate('Check for updates')),
        ),
      ],
    );
  }
}
