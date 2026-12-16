// Not in upstream RustDesk. pride7's boss key: one shortcut minimizes the
// main window and every session window. They come back from the taskbar or
// the Dock.
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/consts.dart';

Future<void> hideAllWindows() async {
  final ids = <int>[kMainWindowId];
  try {
    ids.addAll(await DesktopMultiWindow.getAllSubWindowIds());
  } catch (e) {
    debugPrint('hideAllWindows: list windows: $e');
  }
  for (final id in ids) {
    try {
      await WindowController.fromWindowId(id).minimize();
    } catch (e) {
      debugPrint('hideAllWindows: minimize $id: $e');
    }
  }
}
