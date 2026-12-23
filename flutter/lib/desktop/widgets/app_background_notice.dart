// Not in upstream RustDesk. A small card in an app window that says what does
// not work in the background mode, or what the mode means when it is turned on.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/app_window_model.dart';
import 'package:get/get.dart';

class AppBackgroundNotice extends StatelessWidget {
  final AppWindowModel model;
  const AppBackgroundNotice({Key? key, required this.model}) : super(key: key);

  // The colors of the session toolbar.
  static const _background = Color(0xF2181B21);
  static const _border = Color(0x24FFFFFF);
  static const _foreground = Color(0xFFE6E8EB);
  static const _muted = Color(0xFF9BA2AD);
  static const _button = Color(0x1FFFFFFF);

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.bottomCenter,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Obx(() {
        final notice = model.notice.value;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: notice == null
              ? const SizedBox.shrink()
              : KeyedSubtree(key: ValueKey(notice), child: _card(notice)),
        );
      }),
    );
  }

  Widget _card(AppBackgroundEvent notice) {
    final String title;
    var hint = '';
    switch (notice) {
      case AppBackgroundEvent.on:
        title = 'The other person can keep working';
        hint = 'app_background_tip';
        break;
      case AppBackgroundEvent.click:
        title = 'This only reacts to the real mouse';
        break;
      case AppBackgroundEvent.drop:
        title = 'Items cannot be dragged in the background mode';
        break;
      case AppBackgroundEvent.sameProgram:
        title = 'The other person is using the same program now';
        hint = 'Try again when they are done with it';
        break;
    }
    // Leaving the mode would take the program away from the other person.
    final canLeave =
        notice == AppBackgroundEvent.click || notice == AppBackgroundEvent.drop;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 480),
        decoration: BoxDecoration(
          color: _background,
          border: Border.all(color: _border),
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [
            BoxShadow(
                color: Colors.black38, blurRadius: 16, offset: Offset(0, 6)),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 14),
            const Icon(Icons.flip_to_back, size: 20, color: MyTheme.accent),
            const SizedBox(width: 12),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(translate(title),
                        style: const TextStyle(
                            color: _foreground,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600)),
                    if (hint.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(translate(hint),
                          style: const TextStyle(color: _muted, fontSize: 12)),
                    ],
                  ],
                ),
              ),
            ),
            if (canLeave) ...[
              const SizedBox(width: 12),
              InkWell(
                onTap: () => model.setBackground(false),
                borderRadius: BorderRadius.circular(8),
                child: Ink(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: _button,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(translate('Use the real mouse'),
                      style: const TextStyle(color: _foreground, fontSize: 12)),
                ),
              ),
            ],
            const SizedBox(width: 8),
            Tooltip(
              message: translate('Close'),
              child: InkWell(
                onTap: () => model.notice.value = null,
                borderRadius: BorderRadius.circular(8),
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(Icons.close, size: 16, color: _muted),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ]),
        ),
      ),
    );
  }
}
