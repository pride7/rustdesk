// Not in upstream RustDesk. What an app window shows while there is no picture
// of the app: the list of the peer's apps, and why there is no picture.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/app_window.dart';
import 'package:flutter_hbb/models/app_window_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

const _kDraftTag = 'app-window-draft';

class AppWindowCover extends StatelessWidget {
  final FFI ffi;
  const AppWindowCover({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final model = appWindowOf(ffi);
    if (model == null) return const Offstage();
    return Obx(() {
      if (model.picking.isTrue) return _AppPicker(model: model);
      if (!model.isCovered) return const Offstage();
      // The dialogs of the connection show above it.
      if (model.phase.value == AppWindowPhase.connecting) {
        return Container(color: Colors.transparent);
      }
      return _status(context, model, model.phase.value);
    });
  }

  Widget _status(
      BuildContext context, AppWindowModel model, AppWindowPhase phase) {
    final theme = Theme.of(context);
    final app = model.current.value;
    final name = app?.name ?? '';
    String title;
    String tip = '';
    final buttons = <Widget>[];
    void button(String text, VoidCallback onPressed, {bool main = false}) {
      buttons.add(dialogButton(text, onPressed: onPressed, isOutline: !main));
    }

    switch (phase) {
      case AppWindowPhase.connecting:
      case AppWindowPhase.opening:
      case AppWindowPhase.shown:
        title = translate('Opening {$name}...');
        break;
      case AppWindowPhase.paused:
        title = translate(
            'The remote computer is locked or waiting for permission');
        tip = translate('app_window_paused_tip');
        button('Whole desktop', () => model.openDesktop(context));
        break;
      case AppWindowPhase.closed:
        title = translate('{$name} was closed');
        button('Close', () => closeConnection(id: ffi.id));
        button('Open another app...', model.pick);
        button('Open again', () => model.open(app!), main: true);
        break;
      case AppWindowPhase.failed:
        title = translate('Failed to open {$name}');
        tip = translate(model.error.value);
        button('Whole desktop', () => model.openDesktop(context));
        button('Open another app...', model.pick);
        button('Retry', () => model.open(app!), main: true);
        break;
      case AppWindowPhase.unsupported:
        title = model.peerLabel;
        tip = translate('app_window_unsupported_tip');
        button('Close', () => closeConnection(id: ffi.id));
        button('Whole desktop', () {
          model.openDesktop(context);
          closeConnection(id: ffi.id);
        }, main: true);
        break;
    }
    final waiting =
        phase == AppWindowPhase.opening || phase == AppWindowPhase.shown;
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (name.isNotEmpty) appAvatar(name, 64),
              const SizedBox(height: 18),
              Text(title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w600)),
              if (tip.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(tip,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: theme.hintColor)),
              ],
              if (waiting) ...[
                const SizedBox(height: 20),
                const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2)),
              ],
              if (buttons.isNotEmpty) ...[
                const SizedBox(height: 22),
                Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: buttons),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

class _AppPicker extends StatefulWidget {
  final AppWindowModel model;
  const _AppPicker({Key? key, required this.model}) : super(key: key);

  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  final _search = TextEditingController();

  AppWindowModel get model => widget.model;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final peer = model.peerLabel;
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  if (model.current.value != null)
                    IconButton(
                      tooltip: translate('Back'),
                      icon: const Icon(Icons.arrow_back_ios_new, size: 16),
                      onPressed: () => model.picking.value = false,
                    ).marginOnly(right: 4),
                  Expanded(
                    child: Text(translate('Open app on {$peer}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.bold)),
                  ),
                  IconButton(
                    icon: Icon(Icons.refresh, size: 18, color: theme.hintColor),
                    onPressed: model.refreshApps,
                  ),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: _search,
                  autofocus: true,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) {
                    final shown = _shown();
                    if (shown.isNotEmpty) model.open(shown.first);
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: theme.hintColor.withOpacity(0.08),
                    prefixIcon: const Icon(Icons.search, size: 18),
                    hintText: translate('Search apps'),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide.none),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide.none),
                  ),
                ),
                Expanded(child: Obx(() => _list(context))),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Open windows first, as they are listed.
  List<PeerAppInfo> _shown() {
    final q = _search.text.trim().toLowerCase();
    final apps = (model.apps.value ?? [])
        .where((a) =>
            q.isEmpty ||
            a.name.toLowerCase().contains(q) ||
            a.title.toLowerCase().contains(q))
        .toList();
    return [
      ...apps.where((a) => a.window != 0),
      ...apps.where((a) => a.window == 0)
    ];
  }

  Widget _list(BuildContext context) {
    if (model.apps.value == null) {
      return const Center(
          child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2)));
    }
    final shown = _shown();
    if (shown.isEmpty) {
      return Center(
          child: Text(translate('No apps found'),
              style: TextStyle(color: Theme.of(context).hintColor)));
    }
    final open = shown.where((a) => a.window != 0).toList();
    final others = shown.where((a) => a.window == 0).toList();
    return ListView(
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        if (open.isNotEmpty) ..._group(context, 'Running', open),
        if (others.isNotEmpty) ..._group(context, 'Start menu', others),
      ],
    );
  }

  List<Widget> _group(
      BuildContext context, String title, List<PeerAppInfo> apps) {
    final theme = Theme.of(context);
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 6),
        child: Text(translate(title),
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: theme.hintColor)),
      ),
      Material(
        color: theme.cardColor,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: theme.dividerColor.withOpacity(0.5))),
        child: Column(children: [
          for (var i = 0; i < apps.length; i++) ...[
            if (i > 0)
              Divider(
                  height: 1,
                  indent: 52,
                  color: theme.dividerColor.withOpacity(0.5)),
            _AppRow(model: model, app: apps[i]),
          ]
        ]),
      ),
    ];
  }
}

class _AppRow extends StatefulWidget {
  final AppWindowModel model;
  final PeerAppInfo app;
  const _AppRow({Key? key, required this.model, required this.app})
      : super(key: key);

  @override
  State<_AppRow> createState() => _AppRowState();
}

class _AppRowState extends State<_AppRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final peerId = widget.model.ffi.id;
    final hint = Theme.of(context).hintColor;
    final pinned = isAppPinned(peerId, app);
    final title = app.title == app.name ? '' : app.title;
    return InkWell(
      onHover: (v) => setState(() => _hover = v),
      onTap: () => widget.model.open(app),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          appAvatar(app.name, 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(app.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (title.isNotEmpty)
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: hint)),
              ],
            ),
          ),
          if (_hover || pinned)
            IconButton(
              tooltip: translate(pinned ? 'Unpin' : 'Pin to home'),
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined,
                  color: pinned ? MyTheme.accent : hint),
              onPressed: () async {
                await setAppPinned(peerId, app, !pinned);
                if (mounted) setState(() {});
              },
            ),
        ]),
      ),
    );
  }
}

/// A text box for this computer's input method: the text is composed here and
/// sent to the peer in one go. It stays open for the next one.
void showDesktopDraft(FFI ffi) {
  final controller = TextEditingController();
  Future<void> send({bool enter = false}) async {
    final text = controller.text;
    controller.clear();
    if (text.isNotEmpty) {
      await bind.sessionInputString(sessionId: ffi.sessionId, value: text);
    }
    if (enter) ffi.inputModel.inputKey('VK_RETURN');
  }

  ffi.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate('Draft')),
      contentBoxConstraints: const BoxConstraints(maxWidth: 520),
      content: SizedBox(
        width: 520,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
                send(enter: true),
            const SingleActivator(LogicalKeyboardKey.enter, control: true):
                () => send(enter: true),
          },
          child: TextField(
            controller: controller,
            autofocus: true,
            minLines: 4,
            maxLines: 8,
            keyboardType: TextInputType.multiline,
            decoration: InputDecoration(
              hintText: translate('draft_desktop_tip'),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
      ),
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
        dialogButton('Send', onPressed: () => send(), isOutline: true),
        dialogButton('Send and press Enter', onPressed: () => send(enter: true)),
      ],
      onCancel: close,
    );
  }, tag: _kDraftTag);
}
