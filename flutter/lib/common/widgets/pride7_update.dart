// Not in upstream RustDesk. pride7 turns the official update check off (see
// CHECK_OFFICIAL_UPDATES in src/common.rs), so it asks its own GitHub releases
// instead. src/updater/pride7.rs does the same for the notice on the home page
// and for auto update.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/setting_rows.dart';
import 'package:flutter_hbb/desktop/widgets/update_progress.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;
import 'package:url_launcher/url_launcher_string.dart';

/// The release this build belongs to.
final String kPride7Release = bind.mainGetCommonSync(key: 'pride7-release');
const String kPride7ReleasesPage =
    'https://github.com/pride7/rustdesk/releases/latest';
const String _latestReleaseApi =
    'https://api.github.com/repos/pride7/rustdesk/releases/latest';
// A copy of the latest release on a server in mainland China, where GitHub
// downloads are slow. It syncs from GitHub, so it can lag behind by a release.
const String _mirrorBase = 'https://117.72.222.17/pride7';

class _Release {
  final String tag;
  final String notes;
  final String page;
  // This platform's package on the mirror.
  final String? mirrorDownload;
  const _Release(this.tag, this.notes, this.page, [this.mirrorDownload]);
}

String? _packageSuffix() {
  if (isWindows) return '-install.exe';
  if (isMacOS) return '.dmg';
  if (isAndroid) return '.apk';
  if (isIOS) return '.ipa';
  return null;
}

Future<_Release?> _latestFromGitHub() async {
  try {
    final resp = await http.get(Uri.parse(_latestReleaseApi),
        // GitHub refuses API requests without a User-Agent.
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'RustDesk-pride7',
        });
    if (resp.statusCode != 200) {
      debugPrint('pride7 update check: HTTP ${resp.statusCode}');
      return null;
    }
    final body = json.decode(utf8.decode(resp.bodyBytes));
    final tag = body['tag_name'] as String?;
    if (tag == null) return null;
    return _Release(tag, (body['body'] as String?) ?? '',
        (body['html_url'] as String?) ?? kPride7ReleasesPage);
  } catch (e) {
    debugPrint('pride7 update check failed: $e');
    return null;
  }
}

Future<_Release?> _latestFromMirror() async {
  try {
    final resp = await http.get(Uri.parse('$_mirrorBase/latest.json'),
        headers: {'Cache-Control': 'no-cache'});
    if (resp.statusCode != 200) {
      debugPrint('pride7 mirror check: HTTP ${resp.statusCode}');
      return null;
    }
    final body = json.decode(utf8.decode(resp.bodyBytes));
    final tag = body['tag'] as String?;
    if (tag == null) return null;
    final suffix = _packageSuffix();
    String? download;
    for (final asset in (body['assets'] as List?) ?? const []) {
      final name = asset['name'] as String? ?? '';
      final path = asset['path'] as String?;
      if (suffix != null && path != null && name.endsWith(suffix)) {
        download = '$_mirrorBase/$path';
        break;
      }
    }
    return _Release(tag, (body['notes'] as String?) ?? '',
        (body['page'] as String?) ?? kPride7ReleasesPage, download);
  } catch (e) {
    debugPrint('pride7 mirror check failed: $e');
    return null;
  }
}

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
  final found = await Future.wait([_latestFromGitHub(), _latestFromMirror()]);
  final mirror = found[1];
  var latest = found[0];
  if (mirror != null && (latest == null || !_isNewer(latest.tag, mirror.tag))) {
    latest = mirror;
  }
  final String? tag = latest?.tag;
  final String notes = latest?.notes ?? '';
  final String page = latest?.page ?? kPride7ReleasesPage;
  final String? mirrorDownload =
      identical(latest, mirror) ? mirror?.mirrorDownload : null;
  dialogManager.dismissAll();

  final newer = tag != null && _isNewer(tag, kPride7Release);
  final canInstall = (isWindows || isMacOS) && bind.mainIsInstalled();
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
        if (newer && canInstall)
          dialogButton('Update', onPressed: () => handleUpdate(page)),
        if (newer && !canInstall)
          dialogButton(
              mirrorDownload == null
                  ? 'Download'
                  : '${translate('Download')} (GitHub)', onPressed: () {
            close();
            launchUrlString(page, mode: LaunchMode.externalApplication);
          }),
        if (newer && !canInstall && mirrorDownload != null)
          dialogButton('Download (China mirror)', onPressed: () {
            close();
            launchUrlString(mirrorDownload,
                mode: LaunchMode.externalApplication);
          }),
        if (!newer) dialogButton('OK', onPressed: close),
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
    return SettingRow(
      label: 'pride7',
      note: SelectionArea(child: Text(kPride7Release)),
      trailing: SettingButton(
        label: translate('Check for updates'),
        onPressed: () => checkPride7Update(gFFI.dialogManager),
      ),
    );
  }
}
