part of 'desktop_home_page.dart';

class _LeftPaneStyle {
  static const double width = 240;
  static const double radius = 12;

  static Color? text(BuildContext context) =>
      Theme.of(context).textTheme.titleLarge?.color;

  static Color? muted(BuildContext context) => text(context)?.withOpacity(0.55);

  static Color? hover(BuildContext context) => MyTheme.color(context).highlight;
}

extension _CardLeftPane on _DesktopHomePageState {
  // The regular client opens settings in the main window instead of a tab.
  // The home page stays mounted underneath, so it keeps its state.
  Widget _withInWindowSettings(Widget home) {
    if (bind.isIncomingOnly() || bind.isOutgoingOnly()) return home;
    return Obx(() {
      final page = DesktopTabPage.inWindowSettings.value;
      return Stack(
        fit: StackFit.expand,
        children: [
          Offstage(offstage: page != null, child: home),
          if (page != null)
            DesktopSettingPage(
              initialTabkey: page,
              onBack: () => DesktopTabPage.inWindowSettings.value = null,
            ),
        ],
      );
    });
  }

  // The left pane of the regular client: connect by ID, the devices, the local
  // ID, password and service status on one card, and settings always in sight.
  Widget _buildCardLeftPane(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: gFFI.serverModel,
      child: Container(
        width: _LeftPaneStyle.width,
        color: Theme.of(context).colorScheme.background,
        child: LayoutBuilder(builder: (context, constraints) {
          final desk = Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  translate('Your Desktop'),
                  style: HomeStyle.heading(context),
                ).marginOnly(left: 8, bottom: 8),
                const _LocalDeskCard(),
              ],
            ),
          );
          final deskInSight = constraints.maxHeight >= 460;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 14, 12, 0),
                child: ConnectionPage(compact: true),
              ),
              Expanded(
                child: HomeDeviceList(
                  header: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          buildPresetPasswordWarning(),
                          if (bind.isCustomClient())
                            Center(child: loadPowered(context)),
                          Center(child: loadLogo()),
                          Obx(() => buildHelpCards(stateGlobal.updateUrl.value)),
                        ],
                      ),
                    ),
                  ],
                  footer: [if (!deskInSight) desk],
                ),
              ),
              if (deskInSight) desk,
              if (!bind.isDisableSettings())
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 6, 0, 10),
                  child: HomeSidebarItem(
                    leading: Icon(Icons.settings_outlined,
                        size: 19, color: _LeftPaneStyle.muted(context)),
                    label: translate('Settings'),
                    onTap: DesktopTabPage.onAddSetting,
                  ),
                ),
            ],
          );
        }),
      ),
    );
  }
}

class _LocalDeskCard extends StatelessWidget {
  const _LocalDeskCard();

  static void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(translate('Copied'));
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<ServerModel>(builder: (context, model, _) {
      final showOneTime = model.approveMode != 'click' &&
          model.verificationMethod != kUsePermanentPassword;
      return Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(_LeftPaneStyle.radius),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _label(context, 'ID'),
            Row(
              children: [
                Expanded(child: _value(model.serverId, 22, copyable: true)),
                _CardAction(
                  icon: Icons.copy_rounded,
                  tooltip: 'Copy to clipboard',
                  onTap: () => _copy(model.serverId.text),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _label(context, 'One-time Password'),
            Row(
              children: [
                Expanded(
                    child:
                        _value(model.serverPasswd, 16, copyable: showOneTime)),
                if (showOneTime)
                  _CardAction(
                    icon: Icons.copy_rounded,
                    tooltip: 'Copy to clipboard',
                    onTap: () => _copy(model.serverPasswd.text),
                  ),
                if (showOneTime)
                  _CardAction(
                    icon: Icons.refresh_rounded,
                    tooltip: 'Refresh Password',
                    onTap: () => bind.mainUpdateTemporaryPassword(),
                  ),
                if (!bind.isDisableSettings())
                  _CardAction(
                    icon: Icons.edit_outlined,
                    tooltip: 'Change Password',
                    onTap: () =>
                        DesktopSettingPage.switch2page(SettingsTabKey.safety),
                  ),
              ],
            ),
            const Divider(height: 24),
            const OnlineStatusWidget(compact: true),
          ],
        ),
      );
    });
  }

  Widget _label(BuildContext context, String key) => Text(
        translate(key),
        style: TextStyle(fontSize: 12, color: _LeftPaneStyle.muted(context)),
      );

  Widget _value(TextEditingController controller, double fontSize,
      {required bool copyable}) {
    return GestureDetector(
      onDoubleTap: copyable ? () => _copy(controller.text) : null,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value.text,
            maxLines: 1,
            style: TextStyle(fontSize: fontSize, height: 1.4),
          ),
        ),
      ),
    );
  }
}

class _CardAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _CardAction(
      {required this.icon, required this.tooltip, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: translate(tooltip),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        hoverColor: _LeftPaneStyle.hover(context),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(icon, size: 16, color: _LeftPaneStyle.muted(context)),
        ),
      ),
    );
  }
}

/// Something that needs the user, such as a missing permission.
class _NoticeCard extends StatelessWidget {
  final String title;
  final String content;
  final String btnText;
  final VoidCallback onPressed;
  final String? help;
  final String? link;
  final VoidCallback? onClose;

  const _NoticeCard(
      {required this.title,
      required this.content,
      required this.btnText,
      required this.onPressed,
      this.help,
      this.link,
      this.onClose});

  @override
  Widget build(BuildContext context) {
    final help = this.help;
    final link = this.link;
    final onClose = this.onClose;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(_LeftPaneStyle.radius),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title.isNotEmpty || onClose != null)
            Row(
              children: [
                const Icon(Icons.error_outline_rounded,
                    size: 17, color: Color(0xFFF08A00)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    translate(title),
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
                if (onClose != null)
                  _CardAction(
                      icon: Icons.close_rounded,
                      tooltip: 'Close',
                      onTap: onClose),
              ],
            ).marginOnly(bottom: 6),
          if (content.isNotEmpty)
            Text(
              translate(content),
              style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: _LeftPaneStyle.muted(context)),
            ),
          if (btnText.isNotEmpty)
            SettingButton(
              label: translate(btnText),
              color: MyTheme.accent,
              onPressed: onPressed,
            ).marginOnly(top: 12),
          if (help != null && link != null)
            Center(
              child: InkWell(
                onTap: () => launchUrl(Uri.parse(link)),
                child: Text(
                  translate(help),
                  style: TextStyle(
                      fontSize: 12, color: _LeftPaneStyle.muted(context)),
                ),
              ),
            ).marginOnly(top: 8),
        ],
      ),
    );
  }
}
