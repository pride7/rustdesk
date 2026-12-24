import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/audio_input.dart';
import 'package:flutter_hbb/common/widgets/setting_widgets.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/page_body.dart';
import 'package:flutter_hbb/common/widgets/pride7_update.dart';
import 'package:flutter_hbb/desktop/pages/desktop_keyboard_shortcuts_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart';
import 'package:flutter_hbb/desktop/widgets/home_style.dart';
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart';
import 'package:flutter_hbb/desktop/widgets/setting_rows.dart';
import 'package:flutter_hbb/mobile/widgets/dialog.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/printer_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../common/widgets/dialog.dart';
import '../../common/widgets/login.dart';

const double _kTabWidth = 240;
const double _kCardMaxWidth = 720;
const double _kTitleFontSize = 20;
const Color _accentColor = MyTheme.accent;
const String _kSettingPageControllerTag = 'settingPageController';
const String _kSettingPageTabKeyTag = 'settingPageTabKey';

class _TabInfo {
  late final SettingsTabKey key;
  late final String label;
  late final IconData unselected;
  late final IconData selected;
  _TabInfo(this.key, this.label, this.unselected, this.selected);
}

enum SettingsTabKey {
  general,
  safety,
  network,
  display,
  account,
  printer,
  about,
}

class DesktopSettingPage extends StatefulWidget {
  final SettingsTabKey initialTabkey;
  static final List<SettingsTabKey> tabKeys = [
    if (bind.mainGetBuildinOption(key: kOptionHideGeneralSetting) != 'Y')
      SettingsTabKey.general,
    if (!isWeb &&
        !bind.isOutgoingOnly() &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) != 'Y')
      SettingsTabKey.safety,
    if (!bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideNetworkSetting) != 'Y')
      SettingsTabKey.network,
    if (!bind.isIncomingOnly()) SettingsTabKey.display,
    if (!bind.isDisableAccount()) SettingsTabKey.account,
    if (isWindows &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideRemotePrinterSetting) != 'Y')
      SettingsTabKey.printer,
    SettingsTabKey.about,
  ];

  // Set when the page is shown inside the main window: a back button returns
  // to the home page.
  final VoidCallback? onBack;

  DesktopSettingPage({Key? key, required this.initialTabkey, this.onBack})
      : super(key: key);

  @override
  State<DesktopSettingPage> createState() =>
      _DesktopSettingPageState(initialTabkey);

  static void switch2page(SettingsTabKey page) {
    try {
      int index = tabKeys.indexOf(page);
      if (index == -1) {
        return;
      }
      if (Get.isRegistered<PageController>(tag: _kSettingPageControllerTag) &&
          Get.isRegistered<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag)) {
        DesktopTabPage.onAddSetting(initialPage: page);
        PageController controller =
            Get.find<PageController>(tag: _kSettingPageControllerTag);
        Rx<SettingsTabKey> selected =
            Get.find<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag);
        selected.value = page;
        controller.jumpToPage(index);
      } else {
        DesktopTabPage.onAddSetting(initialPage: page);
      }
    } catch (e) {
      debugPrintStack(label: '$e');
    }
  }
}

class _DesktopSettingPageState extends State<DesktopSettingPage>
    with
        TickerProviderStateMixin,
        AutomaticKeepAliveClientMixin,
        WidgetsBindingObserver {
  late PageController controller;
  late Rx<SettingsTabKey> selectedTab;

  @override
  bool get wantKeepAlive => true;

  final RxBool _block = false.obs;
  final RxBool _canBeBlocked = false.obs;
  Timer? _videoConnTimer;

  _DesktopSettingPageState(SettingsTabKey initialTabkey) {
    var initialIndex = DesktopSettingPage.tabKeys.indexOf(initialTabkey);
    if (initialIndex == -1) {
      initialIndex = 0;
    }
    selectedTab = DesktopSettingPage.tabKeys[initialIndex].obs;
    Get.put<Rx<SettingsTabKey>>(selectedTab, tag: _kSettingPageTabKeyTag);
    controller = PageController(initialPage: initialIndex);
    Get.put<PageController>(controller, tag: _kSettingPageControllerTag);
    controller.addListener(() {
      if (controller.page != null) {
        int page = controller.page!.toInt();
        if (page < DesktopSettingPage.tabKeys.length) {
          selectedTab.value = DesktopSettingPage.tabKeys[page];
        }
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _videoConnTimer =
        periodic_immediate(Duration(milliseconds: 1000), () async {
      if (!mounted) {
        return;
      }
      final blocked = await canBeBlocked();
      if (!mounted) {
        return;
      }
      _canBeBlocked.value = blocked;
    });
  }

  @override
  void dispose() {
    _videoConnTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    Get.delete<PageController>(tag: _kSettingPageControllerTag);
    Get.delete<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag);
    // Get.delete does not dispose a plain ChangeNotifier.
    controller.dispose();
    super.dispose();
  }

  List<_TabInfo> _settingTabs() {
    final List<_TabInfo> settingTabs = <_TabInfo>[];
    for (final tab in DesktopSettingPage.tabKeys) {
      switch (tab) {
        case SettingsTabKey.general:
          settingTabs.add(_TabInfo(
              tab, 'General', Icons.settings_outlined, Icons.settings));
          break;
        case SettingsTabKey.safety:
          settingTabs.add(_TabInfo(tab, 'Security',
              Icons.enhanced_encryption_outlined, Icons.enhanced_encryption));
          break;
        case SettingsTabKey.network:
          settingTabs
              .add(_TabInfo(tab, 'Network', Icons.link_outlined, Icons.link));
          break;
        case SettingsTabKey.display:
          settingTabs.add(_TabInfo(tab, 'Display',
              Icons.desktop_windows_outlined, Icons.desktop_windows));
          break;
        case SettingsTabKey.account:
          settingTabs.add(
              _TabInfo(tab, 'Account', Icons.person_outline, Icons.person));
          break;
        case SettingsTabKey.printer:
          settingTabs
              .add(_TabInfo(tab, 'Printer', Icons.print_outlined, Icons.print));
          break;
        case SettingsTabKey.about:
          settingTabs
              .add(_TabInfo(tab, 'About', Icons.info_outline, Icons.info));
          break;
      }
    }
    return settingTabs;
  }

  List<Widget> _children() {
    final children = List<Widget>.empty(growable: true);
    for (final tab in DesktopSettingPage.tabKeys) {
      switch (tab) {
        case SettingsTabKey.general:
          children.add(const _General());
          break;
        case SettingsTabKey.safety:
          children.add(const _Safety());
          break;
        case SettingsTabKey.network:
          children.add(const _Network());
          break;
        case SettingsTabKey.display:
          children.add(const _Display());
          break;
        case SettingsTabKey.account:
          children.add(const _Account());
          break;
        case SettingsTabKey.printer:
          children.add(const _Printer());
          break;
        case SettingsTabKey.about:
          children.add(const _About());
          break;
      }
    }
    return children;
  }

  Widget _buildBlock({required List<Widget> children}) {
    // check both mouseMoveTime and videoConnCount
    return Obx(() {
      final videoConnBlock =
          _canBeBlocked.value && stateGlobal.videoConnCount > 0;
      return Stack(children: [
        buildRemoteBlock(
          block: _block,
          mask: false,
          use: canBeBlocked,
          child: preventMouseKeyBuilder(
            child: Row(children: children),
            block: videoConnBlock,
          ),
        ),
        if (videoConnBlock)
          Container(
            color: Colors.black.withOpacity(0.5),
          )
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.background,
      body: _buildBlock(
        children: <Widget>[
          SizedBox(
            width: _kTabWidth,
            child: Column(
              children: [
                _header(context),
                Flexible(child: _listView(tabs: _settingTabs())),
              ],
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Container(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _pageTitle(context),
                  Expanded(
                    child: PageView(
                      controller: controller,
                      physics: NeverScrollableScrollPhysics(),
                      children: _children(),
                    ),
                  ),
                ],
              ),
            ),
          )
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    if (widget.onBack != null) return _inWindowHeader(context);
    final settingsText = Text(
      translate('Settings'),
      textAlign: TextAlign.left,
      style: const TextStyle(
        color: _accentColor,
        fontSize: _kTitleFontSize,
        fontWeight: FontWeight.w400,
      ),
    );
    return Row(
      children: [
        if (isWeb)
          IconButton(
            onPressed: () {
              if (Navigator.canPop(context)) {
                Navigator.pop(context);
              }
            },
            icon: Icon(Icons.arrow_back),
          ).marginOnly(left: 5),
        if (isWeb)
          SizedBox(
            height: 62,
            child: Align(
              alignment: Alignment.center,
              child: settingsText,
            ),
          ).marginOnly(left: 20),
        if (!isWeb)
          SizedBox(
            height: 62,
            child: settingsText,
          ).marginOnly(left: 20, top: 10),
        const Spacer(),
      ],
    );
  }

  Widget _inWindowHeader(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HomeSidebarItem(
          leading: Icon(Icons.arrow_back_rounded,
              size: 19, color: HomeStyle.muted(context)),
          label: translate('Home'),
          onTap: widget.onBack!,
        ),
        Text(
          translate('Settings'),
          style: HomeStyle.heading(context),
        ).marginOnly(left: 20, top: 14, bottom: 6),
      ],
    ).marginOnly(top: 13);
  }

  Widget _pageTitle(BuildContext context) {
    return Obx(() {
      final tab = _settingTabs().firstWhereOrNull((t) => t.key == selectedTab.value);
      return SizedBox(
        height: 60,
        child: _centered(Align(
          alignment: Alignment.centerLeft,
          child: Text(
            translate(tab?.label ?? ''),
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
          ),
        )),
      );
    });
  }

  Widget _listView({required List<_TabInfo> tabs}) {
    final scrollController = ScrollController();
    return ListView(
      controller: scrollController,
      children: tabs.map((tab) => _listItem(tab: tab)).toList(),
    );
  }

  Widget _listItem({required _TabInfo tab}) {
    return Obx(() {
      bool selected = tab.key == selectedTab.value;
      return HomeSidebarItem(
        leading: Icon(
          selected ? tab.selected : tab.unselected,
          size: 19,
          color: HomeStyle.muted(context),
        ),
        label: translate(tab.label),
        selected: selected,
        onTap: () {
          if (selectedTab.value != tab.key) {
            int index = DesktopSettingPage.tabKeys.indexOf(tab.key);
            if (index == -1) {
              return;
            }
            controller.jumpToPage(index);
          }
          selectedTab.value = tab.key;
        },
      );
    });
  }
}

//#region pages

class _General extends StatefulWidget {
  const _General({Key? key}) : super(key: key);

  @override
  State<_General> createState() => _GeneralState();
}

class _GeneralState extends State<_General> {
  final RxBool serviceStop =
      isWeb ? RxBool(false) : Get.find<RxBool>(tag: 'stop-service');
  RxBool serviceBtnEnabled = true.obs;
  final GlobalKey _minToolbarOptionKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final scrollController = ScrollController();
    return ListView(
      controller: scrollController,
      children: [
        _Card(title: '', children: [
          if (!isWeb) service(),
          theme(),
          language(),
          if (!isWeb) hwcodec(),
          if (!isWeb) audio(context),
        ]),
        if (!isWeb) record(context),
        if (!isWeb) WaylandCard(),
        other(),
        if (!bind.isIncomingOnly()) keyboardShortcuts(),
      ],
    );
  }

  Widget keyboardShortcuts() {
    // The bindings JSON (LocalConfig key `keyboard-shortcuts`) holds three
    // flags + the bindings list: {enabled, pass_through, bindings}. When the
    // master is off, the pass-through toggle and the Configure entry are
    // hidden — both are meaningless without an active matcher.
    return StatefulBuilder(builder: (context, setLocalState) {
      final enabled = ShortcutModel.isEnabled();
      return _Card(title: 'Keyboard shortcuts', children: [
        _OptionCheckBox(
          context,
          'Enable keyboard shortcuts in remote session',
          kShortcutLocalConfigKey,
          isServer: false,
          optGetter: ShortcutModel.isEnabled,
          optSetter: (_, v) async {
            await ShortcutModel.setEnabled(v);
            setLocalState(() {});
          },
        ),
        if (enabled) ...[
          _OptionCheckBox(
            context,
            'Pass-through to remote',
            kShortcutLocalConfigKey,
            isServer: false,
            optGetter: ShortcutModel.isPassThrough,
            optSetter: (_, v) async {
              await ShortcutModel.setPassThrough(v);
              setLocalState(() {});
            },
            trailing: const InfoTooltipIcon(tipKey: 'shortcut-passthrough-tip'),
          ),
          _ShortcutsConfigureRow(),
        ],
      ]);
    });
  }

  Widget theme() {
    final current = MyTheme.getThemeModePreference().toShortString();
    onChanged(String value) async {
      await MyTheme.changeDarkMode(MyTheme.themeModeFromString(value));
      setState(() {});
    }

    final isOptFixed = isOptionFixed(kCommConfKeyTheme);
    return SettingRow(
      label: translate('Theme'),
      trailing: PopupSelect(
        keys: const ['light', 'dark', 'system'],
        labels: [
          translate('Light'),
          translate('Dark'),
          translate('Follow System'),
        ],
        current: current,
        onChanged: isOptFixed ? null : onChanged,
      ),
    );
  }

  Widget service() {
    if (bind.isOutgoingOnly()) {
      return const Offstage();
    }

    final hideStopService =
        bind.mainGetBuildinOption(key: kOptionHideStopService) == 'Y';

    return Obx(() {
      if (hideStopService && !serviceStop.value) {
        return const Offstage();
      }

      final running = !serviceStop.value;
      return SettingRow(
        label: translate('Service'),
        note: Text(translate(
            running ? 'Service is running' : 'Service is not running')),
        trailing: SettingButton(
          label: translate(running ? 'Stop' : 'Start'),
          onPressed: serviceBtnEnabled.value
              ? () async {
                  serviceBtnEnabled.value = false;
                  await start_service(serviceStop.value);
                  // enable the button after 1 second
                  Future.delayed(const Duration(seconds: 1), () {
                    serviceBtnEnabled.value = true;
                  });
                }
              : null,
        ),
      );
    });
  }

  Widget other() {
    final incomingOnly = bind.isIncomingOnly();
    final outgoingOnly = bind.isOutgoingOnly();
    final showAutoUpdate = (isWindows && bind.mainIsInstalled()) ||
    (isMacOS && bind.mainIsInstalled() && bind.mainIsInstalledDaemon(prompt: false) && !bind.isCustomClient());
    final children = <Widget>[
      if (!isWeb && isWindows && !incomingOnly)
        _OptionCheckBox(
          context,
          'Enable Unicode input',
          kOptionAllowUnicodeInput,
          isServer: false,
          trailing: const InfoTooltipIcon(tipKey: 'unicode-input-tip'),
        ),
      if (!isWeb && !incomingOnly)
        _OptionCheckBox(context, 'Confirm before closing multiple tabs',
            kOptionEnableConfirmClosingTabs,
            isServer: false),
      if (!incomingOnly)
        _OptionCheckBox(
          context,
          'allow-remote-toolbar-docking-any-edge',
          kOptionAllowMultiEdgeToolbarDock,
          isServer: false,
          update: (_) {
            reloadAllWindows();
          },
        ),
      if (!isWeb && !outgoingOnly)
        _OptionCheckBox(context, 'Adaptive bitrate', kOptionEnableAbr),
      if (!isWeb) wallpaper(),
      if (!isWeb && !incomingOnly) ...[
        _OptionCheckBox(
          context,
          'Open connection in new tab',
          kOptionOpenNewConnInTabs,
          isServer: false,
        ),
        Tooltip(
          message: translate('port-forward-mux-tip'),
          child: _OptionCheckBox(
            context,
            'Reuse one connection for port forwarding',
            kOptionEnablePortForwardMux,
            isServer: false,
          ),
        ),
        // though this is related to GUI, but opengl problem affects all users, so put in config rather than local
        if (isLinux)
          Tooltip(
            message: translate('software_render_tip'),
            child: _OptionCheckBox(
              context,
              "Always use software rendering",
              kOptionAllowAlwaysSoftwareRender,
            ),
          ),
        if (!isWeb)
          Tooltip(
            message: translate('texture_render_tip'),
            child: _OptionCheckBox(
              context,
              "Use texture rendering",
              kOptionTextureRender,
              optGetter: bind.mainGetUseTextureRender,
              optSetter: (k, v) async =>
                  await bind.mainSetLocalOption(key: k, value: v ? 'Y' : 'N'),
            ),
          ),
        if (isWindows)
          Tooltip(
            message: translate('d3d_render_tip'),
            child: _OptionCheckBox(
              context,
              "Use D3D rendering",
              kOptionD3DRender,
              isServer: false,
            ),
          ),
      ],
      if (!isWeb && !bind.isCustomClient())
        _OptionCheckBox(
          context,
          'Check for software update on startup',
          kOptionEnableCheckUpdate,
          isServer: false,
        ),
      if (showAutoUpdate)
        _OptionCheckBox(
          context,
          'Auto update',
          kOptionAllowAutoUpdate,
          isServer: true,
        ),
      if (isWindows && !outgoingOnly)
        _OptionCheckBox(
          context,
          'Capture screen using DirectX',
          kOptionDirectxCapture,
        ),
      if (!isWeb && !incomingOnly) ...[
        _OptionCheckBox(
          context,
          'Enable TCP hole punching',
          kOptionEnableTcpPunch,
          isServer: false,
        ),
        _OptionCheckBox(
          context,
          'Enable UDP hole punching',
          kOptionEnableUdpPunch,
          isServer: false,
        ),
        _OptionCheckBox(
          context,
          'Enable IPv6 P2P connection',
          kOptionEnableIpv6Punch,
          isServer: false,
        ),
      ],
      if (!incomingOnly) ...webrtcOptions(context),
      if (!isWeb && !incomingOnly)
        Tooltip(
          message: translate('sync-clipboard-between-sessions-tip'),
          child: _OptionCheckBox(
            context,
            'Sync clipboard between sessions',
            kOptionAllowSyncClipboardBetweenSessions,
            isServer: false,
          ),
        ),
    ];

    // Add client-side wakelock option for desktop platforms
    if (!bind.isIncomingOnly()) {
      children.add(_OptionCheckBox(
        context,
        'keep-awake-during-outgoing-sessions-label',
        kOptionKeepAwakeDuringOutgoingSessions,
        isServer: false,
      ));
    }

    if (!bind.isDisableAccount()) {
      children.add(_OptionCheckBox(
        context,
        'note-at-conn-end-tip',
        kOptionAllowAskForNoteAtEndOfConnection,
        isServer: false,
        optSetter: (key, value) async {
          if (value && !gFFI.userModel.isLogin) {
            final res = await loginDialog();
            if (res != true) return;
          }
          await mainSetLocalBoolOption(key, value);
        },
      ));
    }
    children.add(_OptionCheckBox(
      context,
      'Show monitor switch button on the main toolbar',
      kOptionAllowMonitorSwitchMainToolbar,
      isServer: false,
      update: (enabled) async {
        if (!enabled) {
          await mainSetLocalBoolOption(
              kOptionAllowMonitorSwitchMinToolbar, false);
        }
        if (mounted) setState(() {});
        reloadAllWindows();
        if (enabled) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final ctx = _minToolbarOptionKey.currentContext;
            if (ctx != null) {
              Scrollable.ensureVisible(
                ctx,
                alignment: 0.5,
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
              );
            }
          });
        }
      },
    ));
    if (mainGetLocalBoolOptionSync(kOptionAllowMonitorSwitchMainToolbar)) {
      children.add(KeyedSubtree(
        key: _minToolbarOptionKey,
        child: _OptionCheckBox(
          context,
          'Show on the minimized toolbar',
          kOptionAllowMonitorSwitchMinToolbar,
          isServer: false,
          indented: true,
          update: (_) {
            reloadAllWindows();
          },
        ),
      ));
    }
    return _Card(title: 'Other', children: children);
  }

  Widget wallpaper() {
    if (bind.isOutgoingOnly()) {
      return const Offstage();
    }

    return futureBuilder(future: () async {
      final support = await bind.mainSupportRemoveWallpaper();
      return support;
    }(), hasData: (data) {
      if (data is bool && data == true) {
        bool value = mainGetBoolOptionSync(kOptionAllowRemoveWallpaper);
        return _OptionCheckBox(
          context,
          'Remove wallpaper during incoming sessions',
          kOptionAllowRemoveWallpaper,
          update: (bool v) {
            setState(() {});
          },
          trailing: value
              ? _CountDownButton(
                  text: 'Test',
                  second: 5,
                  onPressed: () {
                    bind.mainTestWallpaper(second: 5);
                  },
                ).marginOnly(left: 12)
              : null,
        );
      }

      return Offstage();
    });
  }

  Widget hwcodec() {
    final hwcodec = bind.mainHasHwcodec();
    final vram = bind.mainHasVram();
    return Offstage(
      offstage: !(hwcodec || vram),
      child: _OptionCheckBox(
        context,
        'Enable hardware codec',
        kOptionEnableHwcodec,
        update: (bool v) {
          if (v) {
            bind.mainCheckHwcodec();
          }
        },
      ),
    );
  }

  Widget audio(BuildContext context) {
    if (bind.isOutgoingOnly()) {
      return const Offstage();
    }

    builder(devices, currentDevice, setDevice) {
      return SettingRow(
        label: translate('Audio Input Device'),
        trailing: PopupSelect(
          keys: devices,
          labels: devices,
          current: currentDevice,
          onChanged: (key) {
            setDevice(key);
            setState(() {});
          },
        ),
      );
    }

    return AudioInput(builder: builder, isCm: false, isVoiceCall: false);
  }

  Widget record(BuildContext context) {
    final showRootDir = isWindows && bind.mainIsInstalled();
    return futureBuilder(future: () async {
      String user_dir = bind.mainVideoSaveDirectory(root: false);
      String root_dir =
          showRootDir ? bind.mainVideoSaveDirectory(root: true) : '';
      bool user_dir_exists = await Directory(user_dir).exists();
      bool root_dir_exists =
          showRootDir ? await Directory(root_dir).exists() : false;
      return {
        'user_dir': user_dir,
        'root_dir': root_dir,
        'user_dir_exists': user_dir_exists,
        'root_dir_exists': root_dir_exists,
      };
    }(), hasData: (data) {
      Map<String, dynamic> map = data as Map<String, dynamic>;
      String user_dir = map['user_dir']!;
      String root_dir = map['root_dir']!;
      bool root_dir_exists = map['root_dir_exists']!;
      bool user_dir_exists = map['user_dir_exists']!;
      return _Card(title: 'Recording', children: [
        if (!bind.isOutgoingOnly())
          _OptionCheckBox(context, 'Automatically record incoming sessions',
              kOptionAllowAutoRecordIncoming),
        if (!bind.isIncomingOnly())
          _OptionCheckBox(context, 'Automatically record outgoing sessions',
              kOptionAllowAutoRecordOutgoing,
              isServer: false),
        if (showRootDir && !bind.isOutgoingOnly())
          _directoryRow(bind.isIncomingOnly() ? 'Directory' : 'Incoming',
              root_dir, root_dir_exists),
        if (!(showRootDir && bind.isIncomingOnly()))
          _directoryRow(
            (showRootDir && !bind.isOutgoingOnly()) ? 'Outgoing' : 'Directory',
            user_dir,
            user_dir_exists,
            trailing: SettingButton(
              label: translate('Change'),
              onPressed: isOptionFixed(kOptionVideoSaveDirectory)
                  ? null
                  : () async {
                      String? initialDirectory;
                      if (await Directory.fromUri(Uri.directory(user_dir))
                          .exists()) {
                        initialDirectory = user_dir;
                      }
                      String? selectedDirectory = await FilePicker.platform
                          .getDirectoryPath(initialDirectory: initialDirectory);
                      if (selectedDirectory != null) {
                        await bind.mainSetLocalOption(
                            key: kOptionVideoSaveDirectory,
                            value: selectedDirectory);
                        setState(() {});
                      }
                    },
            ),
          ),
      ]);
    });
  }

  Widget _directoryRow(String label, String dir, bool exists,
      {Widget? trailing}) {
    return SettingRow(
      label: translate(label),
      note: GestureDetector(
        onTap: exists ? () => launchUrl(Uri.file(dir)) : null,
        child: Text(
          dir,
          style: exists
              ? const TextStyle(decoration: TextDecoration.underline)
              : null,
        ),
      ),
      trailing: trailing,
    );
  }

  Widget language() {
    return futureBuilder(future: () async {
      String langs = await bind.mainGetLangs();
      return {'langs': langs};
    }(), hasData: (res) {
      Map<String, String> data = res as Map<String, String>;
      List<dynamic> langsList = jsonDecode(data['langs']!);
      Map<String, String> langsMap = {for (var v in langsList) v[0]: v[1]};
      List<String> keys = langsMap.keys.toList();
      List<String> values = langsMap.values.toList();
      keys.insert(0, defaultOptionLang);
      values.insert(0, translate('Default'));
      String currentKey = bind.mainGetLocalOption(key: kCommConfKeyLang);
      if (!keys.contains(currentKey)) {
        currentKey = defaultOptionLang;
      }
      final isOptFixed = isOptionFixed(kCommConfKeyLang);
      return SettingRow(
        label: translate('Language'),
        trailing: PopupSelect(
          keys: keys,
          labels: values,
          current: currentKey,
          onChanged: isOptFixed
              ? null
              : (key) async {
                  await bind.mainSetLocalOption(
                      key: kCommConfKeyLang, value: key);
                  if (isWeb) reloadCurrentWindow();
                  if (!isWeb) reloadAllWindows();
                  if (!isWeb) bind.mainChangeLanguage(lang: key);
                },
        ),
      );
    });
  }

  // How long an already-connected relay is held back to give the direct WebRTC
  // attempt a chance to win. It only means anything while WebRTC is on, so it
  // follows the checkbox as an indented sub-option and is hidden outright when
  // the box is clear — the shape `directIp` uses for its port.
  List<Widget> webrtcOptions(BuildContext context) {
    final stored = bind.mainGetLocalOption(key: kOptionRelayFallbackDelay);
    final controller = TextEditingController(text: stored);
    // What the field holds against what is saved. Apply is offered only while
    // the two differ, so an untouched field shows no button at all, and neither
    // does one typed back to its saved value or cleared when nothing was saved
    // — the state an "edited" flag alone would still call dirty.
    final typed = RxString(stored);
    final saved = RxString(stored);
    return [
      _OptionCheckBox(
        context,
        'Enable WebRTC P2P connection',
        kOptionEnableWebrtc,
        isServer: false,
        update: (_) => setState(() {}),
      ),
      () {
        final enabled = mainGetLocalBoolOptionSync(kOptionEnableWebrtc);
        final isOptFixed = isOptionFixed(kOptionRelayFallbackDelay);
        return Offstage(
          offstage: !enabled,
          child: Tooltip(
            message: translate('relay-fallback-delay-tip'),
            child: _SubLabeledWidget(
              context,
              'Relay fallback delay in seconds',
              Row(mainAxisSize: MainAxisSize.min, children: [
                SettingField(
                  controller: controller,
                  hint: '2.5',
                  enabled: enabled && !isOptFixed,
                  onChanged: (v) => typed.value = v,
                  formatters: [
                    // Seconds, at most one decimal. Clearing the field is
                    // allowed and restores the built-in default.
                    FilteringTextInputFormatter.allow(
                        RegExp(r'^([0-9]|[1-9][0-9])(\.[0-9]?)?$')),
                  ],
                ),
                Obx(() => Offstage(
                      offstage: typed.value.trim() == saved.value.trim(),
                      child: SettingButton(
                        label: translate('Apply'),
                        onPressed: enabled &&
                                !isOptFixed &&
                                !typed.value.trim().endsWith('.') &&
                                double.tryParse(typed.value.trim()) != 0
                            ? () async {
                                final v = controller.text.trim();
                                await bind.mainSetLocalOption(
                                    key: kOptionRelayFallbackDelay, value: v);
                                if (controller.text != v) controller.text = v;
                                typed.value = v;
                                saved.value = v;
                              }
                            : null,
                      ).marginOnly(left: 8),
                    ))
              ]),
              enabled: enabled && !isOptFixed,
            ),
          ),
        );
      }(),
    ];
  }
}

enum _AccessMode {
  custom,
  full,
  view,
}

class _Safety extends StatefulWidget {
  const _Safety({Key? key}) : super(key: key);

  @override
  State<_Safety> createState() => _SafetyState();
}

class _SafetyState extends State<_Safety> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  bool locked = settingsLockedAtFirst();
  final scrollController = ScrollController();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return SingleChildScrollView(
        controller: scrollController,
        child: Column(
          children: [
            _lock(locked, 'Unlock Security Settings', () {
              locked = false;
              setState(() => {});
            }),
            preventMouseKeyBuilder(
              block: locked,
              child: Column(children: [
                permissions(context),
                password(context),
                _Card(title: '2FA', children: [tfa()]),
                if (!isChangeIdDisabled())
                  _Card(title: 'ID', children: [changeId()]),
                more(context),
              ]),
            ),
          ],
        ));
  }

  Widget tfa() {
    bool enabled = !locked;
    // Simple temp wrapper for PR check
    tmpWrapper() {
      RxBool has2fa = bind.mainHasValid2FaSync().obs;
      RxBool hasBot = bind.mainHasValidBotSync().obs;
      update() async {
        has2fa.value = bind.mainHasValid2FaSync();
        setState(() {});
      }

      onChanged(bool? checked) async {
        if (checked == false) {
          CommonConfirmDialog(
              gFFI.dialogManager, translate('cancel-2fa-confirm-tip'), () {
            change2fa(callback: update);
          });
        } else {
          change2fa(callback: update);
        }
      }

      final tfa = Obx(() => _switchRow(
            context,
            'enable-2fa-title',
            has2fa.value,
            enabled ? () => onChanged(!has2fa.value) : null,
          ));
      if (!has2fa.value) {
        return tfa;
      }
      updateBot() async {
        hasBot.value = bind.mainHasValidBotSync();
        setState(() {});
      }

      onChangedBot(bool? checked) async {
        if (checked == false) {
          CommonConfirmDialog(
              gFFI.dialogManager, translate('cancel-bot-confirm-tip'), () {
            changeBot(callback: updateBot);
          });
        } else {
          changeBot(callback: updateBot);
        }
      }

      final bot = Tooltip(
        waitDuration: Duration(milliseconds: 300),
        message: translate("enable-bot-tip"),
        child: Obx(() => _switchRow(
              context,
              'Telegram bot',
              hasBot.value,
              enabled ? () => onChangedBot(!hasBot.value) : null,
              indented: true,
            )),
      );

      final trust = Tooltip(
        waitDuration: Duration(milliseconds: 300),
        message: translate("enable-trusted-devices-tip"),
        child: _OptionCheckBox(
            context, "Enable trusted devices", kOptionEnableTrustedDevices,
            optSetter: (key, value) async {
          try {
            await mainSetBoolOption(key, value);
          } catch (error) {
            showToast(error.toString());
          }
        }, enabled: !locked, indented: true, update: (v) {
          setState(() {});
        }),
      );

      return DividedColumn(
        color: HomeStyle.border(context),
        children: [
          tfa,
          bot,
          trust,
          if (mainGetBoolOptionSync(kOptionEnableTrustedDevices)) ...[
            SettingRow.link(
              label: translate('Manage trusted devices'),
              enabled: !locked,
              onTap: () => manageTrustedDeviceDialog(),
            ),
            SettingBlock(
              child: trustedDeviceExpiration(
                enabled: !locked,
                onChanged: () {
                  if (mounted) setState(() {});
                },
              ),
            ),
          ],
        ],
      );
    }

    return tmpWrapper();
  }

  Widget changeId() {
    return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(builder: ((context, model, child) {
          return SettingRow.link(
            label: translate('Change ID'),
            enabled: !locked && model.connectStatus > 0,
            onTap: changeIdDialog,
          );
        })));
  }

  Widget permissions(context) {
    bool enabled = !locked;
    // Simple temp wrapper for PR check
    tmpWrapper() {
      String accessMode = bind.mainGetOptionSync(key: kOptionAccessMode);
      _AccessMode mode;
      if (accessMode == 'full') {
        mode = _AccessMode.full;
      } else if (accessMode == 'view') {
        mode = _AccessMode.view;
      } else {
        mode = _AccessMode.custom;
      }
      String initialKey;
      bool? fakeValue;
      switch (mode) {
        case _AccessMode.custom:
          initialKey = '';
          fakeValue = null;
          break;
        case _AccessMode.full:
          initialKey = 'full';
          fakeValue = true;
          break;
        case _AccessMode.view:
          initialKey = 'view';
          fakeValue = false;
          break;
      }

      return _Card(title: 'Permissions', children: [
        SettingRow(
          label: translate('Access mode'),
          enabled: enabled,
          trailing: PopupSelect(
            keys: [defaultOptionAccessMode, 'full', 'view'],
            labels: [
              translate('Custom'),
              translate('Full Access'),
              translate('Screen Share'),
            ],
            current: initialKey,
            onChanged: enabled && !isOptionFixed(kOptionAccessMode)
                ? (mode) async {
                    await bind.mainSetOption(
                        key: kOptionAccessMode, value: mode);
                    setState(() {});
                  }
                : null,
          ),
        ),
        DividedColumn(
          color: HomeStyle.border(context),
          children: [
            _OptionCheckBox(
                context, 'Enable keyboard/mouse', kOptionEnableKeyboard,
                enabled: enabled, fakeValue: fakeValue),
            if (isWindows)
              _OptionCheckBox(
                  context, 'Enable remote printer', kOptionEnableRemotePrinter,
                  enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(context, 'Enable clipboard', kOptionEnableClipboard,
                enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(
                context, 'Enable file transfer', kOptionEnableFileTransfer,
                enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(context, 'Enable audio', kOptionEnableAudio,
                enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(context, 'Enable camera', kOptionEnableCamera,
                enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(context, 'Enable terminal', kOptionEnableTerminal,
                enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(
                context, 'Enable TCP tunneling', kOptionEnableTunnel,
                enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(
                context, 'Enable remote restart', kOptionEnableRemoteRestart,
                enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(
                context, 'Enable recording session', kOptionEnableRecordSession,
                enabled: enabled, fakeValue: fakeValue),
            if (isWindows)
              _OptionCheckBox(context, 'Enable blocking user input',
                  kOptionEnableBlockInput,
                  enabled: enabled, fakeValue: fakeValue),
            if (bind.mainSupportedPrivacyModeImpls() != '[]')
              _OptionCheckBox(
                  context, 'Enable privacy mode', kOptionEnablePrivacyMode,
                  enabled: enabled, fakeValue: fakeValue),
            _OptionCheckBox(context, 'Enable remote configuration modification',
                kOptionAllowRemoteConfigModification,
                enabled: enabled, fakeValue: fakeValue),
          ],
        ),
      ]);
    }

    return tmpWrapper();
  }

  Widget password(BuildContext context) {
    return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(builder: ((context, model, child) {
          List<String> passwordKeys = [
            kUseTemporaryPassword,
            kUsePermanentPassword,
            kUseBothPasswords,
          ];
          List<String> passwordValues = [
            translate('Use one-time password'),
            translate('Use permanent password'),
            translate('Use both passwords'),
          ];
          bool tmpEnabled = model.verificationMethod != kUsePermanentPassword;
          bool permEnabled = model.verificationMethod != kUseTemporaryPassword;
          final passwordType = SettingRow(
            label: translate('Password type'),
            enabled: !locked,
            trailing: PopupSelect(
              keys: passwordKeys,
              labels: passwordValues,
              current: model.verificationMethod,
              onChanged: locked
                  ? null
                  : (key) async {
                      callback() async {
                        await model.setVerificationMethod(key);
                        await model.updatePasswordModel();
                      }

                      if (key == kUsePermanentPassword &&
                          (await bind.mainGetCommon(
                                  key: "permanent-password-set")) !=
                              "true") {
                        if (isChangePermanentPasswordDisabled()) {
                          await callback();
                          return;
                        }
                        setPasswordDialog(notEmptyCallback: callback);
                        // Shows the type in use until there is a password.
                        setState(() {});
                      } else {
                        await callback();
                      }
                    },
            ),
          );

          final passwordLength = SettingRow(
            label: translate('One-time password length'),
            enabled: tmpEnabled && !locked,
            trailing: PopupSelect(
              keys: const ['6', '8', '10'],
              labels: const ['6', '8', '10'],
              current: model.temporaryPasswordLength,
              onChanged: tmpEnabled && !locked
                  ? (value) async {
                      await model.setTemporaryPasswordLength(value);
                      await model.updatePasswordModel();
                    }
                  : null,
            ),
          );

          final isOptFixedNumOTP =
              isOptionFixed(kOptionAllowNumericOneTimePassword);
          final isNumOPTChangable = !isOptFixedNumOTP && tmpEnabled && !locked;
          final numericOneTimePassword = _switchRow(
            context,
            'Numeric one-time password',
            model.allowNumericOneTimePassword,
            isNumOPTChangable
                ? () => model.switchAllowNumericOneTimePassword()
                : null,
          );

          final modeKeys = <String>[
            'password',
            'click',
            defaultOptionApproveMode
          ];
          final modeValues = [
            translate('Accept sessions via password'),
            translate('Accept sessions via click'),
            translate('Accept sessions via both'),
          ];
          var modeInitialKey = model.approveMode;
          if (!modeKeys.contains(modeInitialKey)) {
            modeInitialKey = defaultOptionApproveMode;
          }
          final usePassword = model.approveMode != 'click';

          final isApproveModeFixed = isOptionFixed(kOptionApproveMode);
          return _Card(title: 'Password', children: [
            SettingRow(
              label: translate('Connection approval'),
              enabled: !locked,
              trailing: PopupSelect(
                keys: modeKeys,
                labels: modeValues,
                current: modeInitialKey,
                onChanged: !locked && !isApproveModeFixed
                    ? (key) => model.setApproveMode(key)
                    : null,
              ),
            ),
            if (usePassword) ...[
              passwordType,
              passwordLength,
              numericOneTimePassword,
              if (!isChangePermanentPasswordDisabled())
                SettingRow.link(
                  label: translate('Set permanent password'),
                  enabled: permEnabled && !locked,
                  onTap: () => setPasswordDialog(),
                ),
            ],
          ]);
        })));
  }

  Widget more(BuildContext context) {
    bool enabled = !locked;
    return _Card(title: 'Security', children: [
      shareRdp(context, enabled),
      _OptionCheckBox(context, 'Deny LAN discovery', 'enable-lan-discovery',
          reverse: true, enabled: enabled),
      ...directIp(context),
      whitelist(),
      idWhitelist(),
      ...autoDisconnect(context),
      _OptionCheckBox(context, 'keep-awake-during-incoming-sessions-label',
          kOptionKeepAwakeDuringIncomingSessions,
          reverse: false, enabled: enabled),
      if (bind.mainIsInstalled())
        _OptionCheckBox(context, 'allow-only-conn-window-open-tip',
            'allow-only-conn-window-open',
            reverse: false, enabled: enabled),
      if (bind.mainIsInstalled() && !isUnlockPinDisabled()) unlockPin()
    ]);
  }

  shareRdp(BuildContext context, bool enabled) {
    onChanged(bool b) async {
      await bind.mainSetShareRdp(enable: b);
      setState(() {});
    }

    bool value = bind.mainIsShareRdp();
    return Offstage(
      offstage: !(isWindows && bind.mainIsInstalled()),
      child: _switchRow(context, 'Enable RDP session sharing', value,
          enabled ? () => onChanged(!value) : null),
    );
  }

  List<Widget> directIp(BuildContext context) {
    TextEditingController controller = TextEditingController();
    update(bool v) => setState(() {});
    RxBool applyEnabled = false.obs;
    return [
      _OptionCheckBox(context, 'Enable direct IP access', kOptionDirectServer,
          update: update, enabled: !locked),
      () {
        // Simple temp wrapper for PR check
        tmpWrapper() {
          bool enabled = option2bool(kOptionDirectServer,
              bind.mainGetOptionSync(key: kOptionDirectServer));
          if (!enabled) applyEnabled.value = false;
          controller.text =
              bind.mainGetOptionSync(key: kOptionDirectAccessPort);
          final isOptFixed = isOptionFixed(kOptionDirectAccessPort);
          return Offstage(
            offstage: !enabled,
            child: _SubLabeledWidget(
              context,
              'Port',
              Row(mainAxisSize: MainAxisSize.min, children: [
                SettingField(
                  controller: controller,
                  hint: '21118',
                  enabled: enabled && !locked && !isOptFixed,
                  onChanged: (_) => applyEnabled.value = true,
                  formatters: [
                    FilteringTextInputFormatter.allow(RegExp(
                        r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$')),
                  ],
                ),
                Obx(() => SettingButton(
                      label: translate('Apply'),
                      onPressed: applyEnabled.value &&
                              enabled &&
                              !locked &&
                              !isOptFixed
                          ? () async {
                              applyEnabled.value = false;
                              await bind.mainSetOption(
                                  key: kOptionDirectAccessPort,
                                  value: controller.text);
                            }
                          : null,
                    )).marginOnly(left: 8),
              ]),
              enabled: enabled && !locked && !isOptFixed,
            ),
          );
        }

        return tmpWrapper();
      }(),
    ];
  }

  Widget whitelist() {
    bool enabled = !locked;
    // Simple temp wrapper for PR check
    tmpWrapper() {
      RxBool hasWhitelist = whitelistNotEmpty().obs;
      update() async {
        hasWhitelist.value = whitelistNotEmpty();
      }

      onChanged(bool? checked) async {
        changeWhiteList(callback: update);
      }

      final isOptFixed = isOptionFixed(kOptionWhitelist);
      return Tooltip(
        message: translate('whitelist_tip'),
        child: Obx(() => _switchRow(
              context,
              'Use IP Whitelisting',
              hasWhitelist.value,
              enabled ? () => onChanged(!hasWhitelist.value) : null,
              enabled: enabled && !isOptFixed,
              labelSuffix: hasWhitelist.value
                  ? const Icon(Icons.warning_amber_rounded,
                          size: 18, color: Color.fromARGB(255, 255, 204, 0))
                      .marginOnly(left: 6)
                  : null,
            )),
      );
    }

    return tmpWrapper();
  }

  Widget idWhitelist() {
    bool enabled = !locked;
    RxBool hasIdWhitelist = idWhitelistNotEmpty().obs;
    update() async {
      hasIdWhitelist.value = idWhitelistNotEmpty();
    }

    onChanged(bool? checked) async {
      changeIdWhiteList(callback: update);
    }

    final isOptFixed = isOptionFixed(kOptionIdWhitelist);
    return Tooltip(
      message: translate('id_whitelist_tip'),
      child: Obx(() => _switchRow(
            context,
            'Use ID whitelisting',
            hasIdWhitelist.value,
            enabled ? () => onChanged(!hasIdWhitelist.value) : null,
            enabled: enabled && !isOptFixed,
            labelSuffix: hasIdWhitelist.value
                ? const Icon(Icons.warning_amber_rounded,
                        size: 18, color: Color.fromARGB(255, 255, 204, 0))
                    .marginOnly(left: 6)
                : null,
          )),
    );
  }

  Widget hide_cm(bool enabled) {
    return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(builder: (context, model, child) {
          final enableHideCm = model.approveMode == 'password' &&
              model.verificationMethod == kUsePermanentPassword;
          onHideCmChanged(bool? b) {
            if (b != null) {
              bind.mainSetOption(
                  key: 'allow-hide-cm', value: bool2option('allow-hide-cm', b));
            }
          }

          return Tooltip(
              message: enableHideCm ? "" : translate('hide_cm_tip'),
              child: GestureDetector(
                onTap:
                    enableHideCm ? () => onHideCmChanged(!model.hideCm) : null,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        translate('Hide connection management window'),
                        style: TextStyle(
                            color: disabledTextColor(
                                context, enabled && enableHideCm)),
                      ),
                    ),
                    _MacSwitch(
                        value: model.hideCm, enabled: enabled && enableHideCm),
                  ],
                ),
              ));
        }));
  }

  List<Widget> autoDisconnect(BuildContext context) {
    TextEditingController controller = TextEditingController();
    update(bool v) => setState(() {});
    RxBool applyEnabled = false.obs;
    return [
      _OptionCheckBox(
          context, 'auto_disconnect_option_tip', kOptionAllowAutoDisconnect,
          update: update, enabled: !locked),
      () {
        bool enabled = option2bool(kOptionAllowAutoDisconnect,
            bind.mainGetOptionSync(key: kOptionAllowAutoDisconnect));
        if (!enabled) applyEnabled.value = false;
        controller.text =
            bind.mainGetOptionSync(key: kOptionAutoDisconnectTimeout);
        final isOptFixed = isOptionFixed(kOptionAutoDisconnectTimeout);
        return Offstage(
          offstage: !enabled,
          child: _SubLabeledWidget(
            context,
            'Timeout in minutes',
            Row(mainAxisSize: MainAxisSize.min, children: [
              SettingField(
                controller: controller,
                hint: '10',
                enabled: enabled && !locked && !isOptFixed,
                onChanged: (_) => applyEnabled.value = true,
                formatters: [
                  FilteringTextInputFormatter.allow(RegExp(
                      r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$')),
                ],
              ),
              Obx(() => SettingButton(
                    label: translate('Apply'),
                    onPressed:
                        applyEnabled.value && enabled && !locked && !isOptFixed
                            ? () async {
                                applyEnabled.value = false;
                                await bind.mainSetOption(
                                    key: kOptionAutoDisconnectTimeout,
                                    value: controller.text);
                              }
                            : null,
                  )).marginOnly(left: 8),
            ]),
            enabled: enabled && !locked && !isOptFixed,
          ),
        );
      }(),
    ];
  }

  Widget unlockPin() {
    bool enabled = !locked;
    RxString unlockPin = bind.mainGetUnlockPin().obs;
    update() async {
      unlockPin.value = bind.mainGetUnlockPin();
    }

    onChanged(bool? checked) async {
      changeUnlockPinDialog(unlockPin.value, update);
    }

    final isOptFixed = isOptionFixed(kOptionWhitelist);
    return Obx(() => _switchRow(
          context,
          'Unlock with PIN',
          unlockPin.isNotEmpty,
          enabled ? () => onChanged(!unlockPin.isNotEmpty) : null,
          enabled: enabled && !isOptFixed,
        ));
  }
}

class _Network extends StatefulWidget {
  const _Network({Key? key}) : super(key: key);

  @override
  State<_Network> createState() => _NetworkState();
}

class _NetworkState extends State<_Network> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  bool locked = settingsLockedAtFirst();

  final scrollController = ScrollController();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(controller: scrollController, children: [
      _lock(locked, 'Unlock Network Settings', () {
        locked = false;
        setState(() => {});
      }),
      preventMouseKeyBuilder(
        block: locked,
        child: Column(children: [
          network(context),
        ]),
      ),
    ]);
  }

  Widget network(BuildContext context) {
    final hideServer =
        bind.mainGetBuildinOption(key: kOptionHideServerSetting) == 'Y';
    final hideProxy =
        isWeb || bind.mainGetBuildinOption(key: kOptionHideProxySetting) == 'Y';
    final hideWebSocket = isWeb ||
        bind.mainGetBuildinOption(key: kOptionHideWebSocketSetting) == 'Y';

    if (hideServer && hideProxy && hideWebSocket) {
      return Offstage();
    }

    // Helper function to create network setting ListTiles
    Widget listTile({
      required IconData icon,
      required String title,
      VoidCallback? onTap,
      Widget? trailing,
      bool showTooltip = false,
      String tooltipMessage = '',
    }) {
      final info = showTooltip
          ? Tooltip(
              waitDuration: Duration(milliseconds: 250),
              message: translate(tooltipMessage),
              child: Icon(
                Icons.help_outline,
                size: 15,
                color: HomeStyle.muted(context),
              ).marginOnly(left: 6),
            )
          : null;

      if (trailing == null && onTap != null) {
        return SettingRow.link(
          label: translate(title),
          icon: icon,
          enabled: !locked,
          onTap: onTap,
        );
      }
      return SettingRow(
        label: translate(title),
        icon: icon,
        labelSuffix: info,
        trailing: trailing,
        enabled: !locked,
      );
    }

    Widget switchWidget(IconData icon, String title, String tooltipMessage,
            String optionKey) =>
        listTile(
          icon: icon,
          title: title,
          showTooltip: true,
          tooltipMessage: tooltipMessage,
          trailing: _macSwitchButton(
            value: mainGetBoolOptionSync(optionKey),
            onChanged: locked || isOptionFixed(optionKey)
                ? null
                : (value) {
                    mainSetBoolOption(optionKey, value);
                    setState(() {});
                  },
          ),
        );

    final outgoingOnly = bind.isOutgoingOnly();

    return _Card(
      title: '',
      children: [
        if (!hideServer)
          listTile(
            icon: Icons.dns_outlined,
            title: 'ID/Relay Server',
            onTap: () => showServerSettings(gFFI.dialogManager, setState),
          ),
        if (!hideProxy)
          listTile(
            icon: Icons.network_ping_outlined,
            title: 'Socks5/Http(s) Proxy',
            onTap: changeSocks5Proxy,
          ),
        if (!hideWebSocket)
          switchWidget(
              Icons.web_asset_outlined,
              'Use WebSocket',
              '${translate('websocket_tip')}\n\n${translate('server-oss-not-support-tip')}',
              kOptionAllowWebSocket),
        if (!isWeb)
          futureBuilder(
            future: bind.mainIsUsingPublicServer(),
            hasData: (isUsingPublicServer) {
              if (isUsingPublicServer) {
                return Offstage();
              } else {
                return DividedColumn(
                  color: HomeStyle.border(context),
                  children: [
                    switchWidget(
                        Icons.no_encryption_outlined,
                        'Allow insecure TLS fallback',
                        'allow-insecure-tls-fallback-tip',
                        kOptionAllowInsecureTLSFallback),
                    if (!outgoingOnly)
                      listTile(
                        icon: Icons.lan_outlined,
                        title: 'Disable UDP',
                        showTooltip: true,
                        tooltipMessage:
                            '${translate('disable-udp-tip')}\n\n${translate('server-oss-not-support-tip')}',
                        trailing: _macSwitchButton(
                          value: bind.mainGetOptionSync(
                                  key: kOptionDisableUdp) ==
                              'Y',
                          onChanged: locked || isOptionFixed(kOptionDisableUdp)
                              ? null
                              : (value) async {
                                  await bind.mainSetOption(
                                      key: kOptionDisableUdp,
                                      value: value ? 'Y' : 'N');
                                  setState(() {});
                                },
                        ),
                      ),
                  ],
                );
              }
            },
          ),
      ],
    );
  }
}

bool shouldShowKeyboardModeSetting() {
  if (isWeb) return true;
  final supportedInputSources = bind.mainSupportedInputSource();
  if (supportedInputSources.isEmpty) return false;
  try {
    final sources = jsonDecode(supportedInputSources);
    return sources is List &&
        sources.any((source) =>
            source is List &&
            source.isNotEmpty &&
            source.first != 'Input source 2');
  } on FormatException catch (e) {
    debugPrint('Failed to decode supported input sources: $e');
    return false;
  }
}

class _Display extends StatefulWidget {
  const _Display({Key? key}) : super(key: key);

  @override
  State<_Display> createState() => _DisplayState();
}

class _DisplayState extends State<_Display> {
  @override
  Widget build(BuildContext context) {
    final scrollController = ScrollController();
    return ListView(controller: scrollController, children: [
      _Card(title: '', children: [
        viewStyle(context),
        ...scrollStyle(context),
        ...imageQuality(context),
        fps(context),
        codec(context),
      ]),
      _Card(title: '', children: [
        if (isDesktop) trackpadSpeed(context),
        if (shouldShowKeyboardModeSetting()) keyboardMode(),
        if (!isWeb) privacyModeImpl(context),
      ]),
      other(context),
    ]);
  }

  Widget viewStyle(BuildContext context) {
    final isOptFixed = isOptionFixed(kOptionViewStyle);
    onChanged(String value) async {
      await bind.mainSetUserDefaultOption(key: kOptionViewStyle, value: value);
      setState(() {});
    }

    final groupValue = bind.mainGetUserDefaultOption(key: kOptionViewStyle);
    return _choiceRow(
      'Default View Style',
      {
        kRemoteViewStyleOriginal: 'Scale original',
        kRemoteViewStyleAdaptive: 'Scale adaptive',
      },
      groupValue,
      isOptFixed ? null : onChanged,
    );
  }

  List<Widget> scrollStyle(BuildContext context) {
    final isOptFixed = isOptionFixed(kOptionScrollStyle);
    onChanged(String value) async {
      await bind.mainSetUserDefaultOption(
          key: kOptionScrollStyle, value: value);
      setState(() {});
    }

    final groupValue = bind.mainGetUserDefaultOption(key: kOptionScrollStyle);

    onEdgeScrollEdgeThicknessChanged(double value) async {
      await bind.mainSetUserDefaultOption(
          key: kOptionEdgeScrollEdgeThickness, value: value.round().toString());
      setState(() {});
    }

    return [
      _choiceRow(
        'Default Scroll Style',
        {
          kRemoteScrollStyleAuto: 'ScrollAuto',
          kRemoteScrollStyleBar: 'Scrollbar',
          if (!isWeb) kRemoteScrollStyleEdge: 'ScrollEdge',
        },
        groupValue,
        isOptFixed ? null : onChanged,
      ),
      if (!isWeb && groupValue == kRemoteScrollStyleEdge)
        SettingBlock(
          child: EdgeThicknessControl(
            value: double.tryParse(bind.mainGetUserDefaultOption(
                    key: kOptionEdgeScrollEdgeThickness)) ??
                100.0,
            onChanged: isOptionFixed(kOptionEdgeScrollEdgeThickness)
                ? null
                : onEdgeScrollEdgeThicknessChanged,
          ),
        ),
    ];
  }

  List<Widget> imageQuality(BuildContext context) {
    onChanged(String value) async {
      await bind.mainSetUserDefaultOption(
          key: kOptionImageQuality, value: value);
      setState(() {});
    }

    final isOptFixed = isOptionFixed(kOptionImageQuality);
    final groupValue = bind.mainGetUserDefaultOption(key: kOptionImageQuality);
    return [
      _choiceRow(
        'Default Image Quality',
        {
          kRemoteImageQualityBest: 'Good image quality',
          kRemoteImageQualityBalanced: 'Balanced',
          kRemoteImageQualityLow: 'Optimize reaction time',
          kRemoteImageQualityCustom: 'Custom',
        },
        groupValue,
        isOptFixed ? null : onChanged,
      ),
      if (groupValue == kRemoteImageQualityCustom)
        SettingBlock(child: customImageQualitySetting()),
    ];
  }

  Widget fps(BuildContext context) {
    const key = 'custom-fps';
    onChanged(String value) async {
      await bind.mainSetUserDefaultOption(key: key, value: value);
      setState(() {});
    }

    final isOptFixed = isOptionFixed(key);
    final groupValue =
        '${double.tryParse(bind.mainGetUserDefaultOption(key: key))?.round() ?? kDefaultFps.round()}';
    return _choiceRow(
      'Default FPS',
      {for (final v in const [30, 60, 90, 120]) '$v': '$v FPS'},
      groupValue,
      isOptFixed ? null : onChanged,
    );
  }

  Widget trackpadSpeed(BuildContext context) {
    final initSpeed =
        (int.tryParse(bind.mainGetUserDefaultOption(key: kKeyTrackpadSpeed)) ??
            kDefaultTrackpadSpeed);
    final curSpeed = SimpleWrapper(initSpeed);
    void onDebouncer(int v) {
      bind.mainSetUserDefaultOption(
          key: kKeyTrackpadSpeed, value: v.toString());
      // It's better to notify all sessions that the default speed is changed.
      // But it may also be ok to take effect in the next connection.
    }

    return SettingRow(
      label: translate('Default trackpad speed'),
      trailing: TrackpadSpeedWidget(
        value: curSpeed,
        onDebouncer: onDebouncer,
      ),
    );
  }

  Widget keyboardMode() {
    return _choiceRow(
      'Keyboard mode',
      {
        kKeyMapMode: 'Map mode',
        kKeyTranslateMode: 'Translate mode',
        kKeyLegacyMode: 'Legacy mode',
      },
      bind.mainGetUserDefaultOption(key: kOptionKeyboardMode),
      isOptionFixed(kOptionKeyboardMode)
          ? null
          : (mode) async {
              await bind.mainSetUserDefaultOption(
                  key: kOptionKeyboardMode, value: mode);
              if (mounted) setState(() {});
            },
    );
  }

  Widget codec(BuildContext context) {
    onChanged(String value) async {
      await bind.mainSetUserDefaultOption(
          key: kOptionCodecPreference, value: value);
      setState(() {});
    }

    final groupValue =
        bind.mainGetUserDefaultOption(key: kOptionCodecPreference);
    final isOptFixed = isOptionFixed(kOptionCodecPreference);
    final codecs = {'auto': 'Auto', 'vp8': 'VP8', 'vp9': 'VP9', 'av1': 'AV1'};
    try {
      final Map codecsJson = jsonDecode(bind.mainSupportedHwdecodings());
      if (codecsJson['h264'] ?? false) codecs['h264'] = 'H264';
      if (codecsJson['h265'] ?? false) codecs['h265'] = 'H265';
    } catch (e) {
      debugPrint("failed to parse supported hwdecodings, err=$e");
    }
    return _choiceRow(
        'Default Codec', codecs, groupValue, isOptFixed ? null : onChanged);
  }

  Widget privacyModeImpl(BuildContext context) {
    final supportedPrivacyModeImpls = bind.mainSupportedPrivacyModeImpls();
    late final List<dynamic> privacyModeImpls;
    try {
      privacyModeImpls = jsonDecode(supportedPrivacyModeImpls);
    } catch (e) {
      debugPrint('failed to parse supported privacy mode impls, err=$e');
      return Offstage();
    }
    if (privacyModeImpls.length < 2) {
      return Offstage();
    }

    final key = 'privacy-mode-impl-key';
    onChanged(String value) async {
      await bind.mainSetOption(key: key, value: value);
      setState(() {});
    }

    String groupValue = bind.mainGetOptionSync(key: key);
    if (groupValue.isEmpty) {
      groupValue = bind.mainDefaultPrivacyModeImpl();
    }
    return _choiceRow(
      'Privacy mode',
      {for (final impl in privacyModeImpls) impl[0]: impl[1]},
      groupValue,
      onChanged,
    );
  }

  Widget otherRow(String label, String key) {
    final value = getOtherDefaultSettingOption(key) == 'Y';
    final isOptFixed = isOtherDefaultSettingReadOnly(key);
    onChanged(bool b) async {
      await setOtherDefaultSettingOption(
        key,
        b ? 'Y' : (key == kOptionEnableFileCopyPaste ? 'N' : defaultOptionNo),
      );
      setState(() {});
    }

    return _switchRow(
        context, label, value, isOptFixed ? null : () => onChanged(!value));
  }

  Widget other(BuildContext context) {
    final children =
        otherDefaultSettings().map((e) => otherRow(e.$1, e.$2)).toList();
    return _Card(title: 'Other Default Options', children: children);
  }
}

class _Account extends StatefulWidget {
  const _Account({Key? key}) : super(key: key);

  @override
  State<_Account> createState() => _AccountState();
}

class _AccountState extends State<_Account> {
  @override
  Widget build(BuildContext context) {
    final scrollController = ScrollController();
    return ListView(
      controller: scrollController,
      children: [
        _Card(title: '', children: [
          Obx(() => gFFI.userModel.userName.value.isEmpty
              ? SettingRow(
                  label: translate('Account'),
                  icon: Icons.person_outline,
                  trailing: SettingButton(
                      label: translate('Login'), onPressed: loginDialog),
                )
              : useInfo()),
        ]),
      ],
    );
  }

  Widget useInfo() {
    final avatarWidget = _buildUserAvatar();
    return SettingBlock(
      child: Row(
        children: [
          if (avatarWidget != null) avatarWidget,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  gFFI.userModel.displayNameOrUserName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                SelectionArea(
                  child: Text(
                    '@${gFFI.userModel.userName.value}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13, color: HomeStyle.muted(context)),
                  ),
                ),
              ],
            ),
          ),
          SettingButton(
              label: translate('Logout'), onPressed: logOutConfirmDialog),
        ],
      ),
    );
  }

  Widget? _buildUserAvatar() {
    // Resolve relative avatar path at display time
    final avatar =
        bind.mainResolveAvatarUrl(avatar: gFFI.userModel.avatar.value);
    return buildAvatarWidget(
      avatar: avatar,
      size: 44,
    );
  }
}

class _Checkbox extends StatefulWidget {
  final String label;
  final bool Function() getValue;
  final Future<void> Function(bool) setValue;

  const _Checkbox(
      {Key? key,
      required this.label,
      required this.getValue,
      required this.setValue})
      : super(key: key);

  @override
  State<_Checkbox> createState() => _CheckboxState();
}

class _CheckboxState extends State<_Checkbox> {
  var value = false;

  @override
  initState() {
    super.initState();
    value = widget.getValue();
  }

  @override
  Widget build(BuildContext context) {
    onChanged(bool b) async {
      await widget.setValue(b);
      setState(() {
        value = widget.getValue();
      });
    }

    return _switchRow(context, widget.label, value, () => onChanged(!value));
  }
}

class _Printer extends StatefulWidget {
  const _Printer({super.key});

  @override
  State<_Printer> createState() => __PrinterState();
}

class __PrinterState extends State<_Printer> {
  @override
  Widget build(BuildContext context) {
    final scrollController = ScrollController();
    return ListView(controller: scrollController, children: [
      outgoing(context),
      incoming(context),
    ]);
  }

  Widget outgoing(BuildContext context) {
    final isSupportPrinterDriver =
        bind.mainGetCommonSync(key: 'is-support-printer-driver') == 'true';

    Widget tip(String text) =>
        SettingBlock(child: Text(translate(text)));

    Widget tipOsNotSupported() => tip('printer-os-requirement-tip');

    Widget tipClientNotInstalled() =>
        tip('printer-requires-installed-{$appName}-client-tip');

    Widget tipPrinterNotInstalled() {
      final failedMsg = ''.obs;
      platformFFI.registerEventHandler(
          'install-printer-res', 'install-printer-res', (evt) async {
        if (evt['success'] as bool) {
          setState(() {});
        } else {
          failedMsg.value = evt['msg'] as String;
        }
      }, replace: true);
      return Obx(() => SettingRow(
            label: failedMsg.value.isEmpty
                ? translate('printer-{$appName}-not-installed-tip')
                : failedMsg.value,
            trailing: SettingButton(
              label: translate('Install {$appName} Printer'),
              onPressed: () {
                failedMsg.value = '';
                bind.mainSetCommon(key: 'install-printer', value: '');
              },
            ),
          ));
    }

    Widget tipReady() => tip('printer-{$appName}-ready-tip');

    final installed = bind.mainIsInstalled();
    // `is-printer-installed` may fail, but it's rare case.
    // Add additional error message here if it's really needed.
    final isPrinterInstalled =
        bind.mainGetCommonSync(key: 'is-printer-installed') == 'true';

    final List<Widget> children = [];
    if (!isSupportPrinterDriver) {
      children.add(tipOsNotSupported());
    } else {
      children.addAll([
        if (!installed) tipClientNotInstalled(),
        if (installed && !isPrinterInstalled) tipPrinterNotInstalled(),
        if (installed && isPrinterInstalled) tipReady()
      ]);
    }
    return _Card(title: 'Outgoing Print Jobs', children: children);
  }

  Widget incoming(BuildContext context) {
    onRadioChanged(String value) async {
      await bind.mainSetLocalOption(
          key: kKeyPrinterIncomingJobAction, value: value);
      setState(() {});
    }

    PrinterOptions printerOptions = PrinterOptions.load();
    return _Card(title: '', children: [
      _choiceRow(
        'Incoming Print Jobs',
        {
          kValuePrinterIncomingJobDismiss: 'Dismiss',
          kValuePrinterIncomingJobDefault: 'use-the-default-printer-tip',
          kValuePrinterIncomingJobSelected: 'use-the-selected-printer-tip',
        },
        printerOptions.action,
        onRadioChanged,
      ),
      if (printerOptions.printerNames.isNotEmpty &&
          printerOptions.action == kValuePrinterIncomingJobSelected)
        SettingRow(
          label: translate('Printer'),
          trailing: PopupSelect(
            keys: printerOptions.printerNames,
            labels: printerOptions.printerNames,
            current: printerOptions.printerName,
            onChanged: (value) async {
              await bind.mainSetLocalOption(
                  key: kKeyPrinterSelected, value: value);
              setState(() {});
            },
          ),
        ),
      _OptionCheckBox(
        context,
        'auto-print-tip',
        kKeyPrinterAllowAutoPrint,
        isServer: false,
        enabled: printerOptions.action != kValuePrinterIncomingJobDismiss,
      )
    ]);
  }
}

class _About extends StatefulWidget {
  const _About({Key? key}) : super(key: key);

  @override
  State<_About> createState() => _AboutState();
}

class _AboutState extends State<_About> {
  @override
  Widget build(BuildContext context) {
    return futureBuilder(future: () async {
      final license = await bind.mainGetLicense();
      final version = await bind.mainGetVersion();
      final buildDate = await bind.mainGetBuildDate();
      final fingerprint = await bind.mainGetFingerprint();
      final myId = await bind.mainGetMyId();
      return {
        'license': license,
        'version': version,
        'buildDate': buildDate,
        'fingerprint': fingerprint,
        'myId': myId
      };
    }(), hasData: (data) {
      final license = data['license'].toString();
      final version = data['version'].toString();
      final buildDate = data['buildDate'].toString();
      final fingerprint = data['fingerprint'].toString();
      final myId = data['myId'].toString();
      final scrollController = ScrollController();
      return SingleChildScrollView(
        controller: scrollController,
        child: Column(children: [
          _Card(title: '', children: [
            _infoRow('Version', version),
            const Pride7UpdateRow(),
            // Also under General, where upstream has it.
            if (!bind.isCustomClient() &&
                bind.mainIsInstalled() &&
                (isWindows ||
                    (isMacOS && bind.mainIsInstalledDaemon(prompt: false))))
              _OptionCheckBox(context, 'Auto update', kOptionAllowAutoUpdate,
                  note: 'pride7-auto-update-tip'),
            _infoRow('Build Date', buildDate),
            if (!isWeb && fingerprint.isNotEmpty)
              _infoRow('Fingerprint', fingerprint),
            _infoRow('ID', myId),
            SettingRow.link(
              label: translate('Privacy Statement'),
              onTap: () => launchUrlString('https://rustdesk.com/privacy.html'),
            ),
            SettingRow.link(
              label: translate('Website'),
              onTap: () => launchUrlString('https://rustdesk.com'),
            ),
          ]),
          _centered(SelectionArea(
            child: Text(
              [
                'Copyright © ${DateTime.now().toString().substring(0, 4)} Purslane Tech Pte. Ltd.',
                if (license.isNotEmpty) license,
                translate('Slogan_tip'),
              ].join('\n'),
              style: TextStyle(
                  fontSize: 12, height: 1.6, color: HomeStyle.muted(context)),
            ),
          )).marginOnly(left: 4, bottom: 20),
        ]),
      );
    });
  }

  Widget _infoRow(String label, String value) => SettingRow(
        label: translate(label),
        trailing: SelectionArea(
          child: Text(value,
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 13, color: HomeStyle.muted(context))),
        ),
      );
}

//#endregion

//#region components

// ignore: non_constant_identifier_names
Widget _Card(
    {required String title,
    required List<Widget> children,
    List<Widget>? title_suffix}) {
  return _GroupCard(title: title, titleSuffix: title_suffix, children: children);
}

// A macOS-style settings group: a small heading over a rounded box of rows.
class _GroupCard extends StatelessWidget {
  final String title;
  final List<Widget>? titleSuffix;
  final List<Widget> children;

  const _GroupCard(
      {required this.title, required this.children, this.titleSuffix});

  @override
  Widget build(BuildContext context) {
    return _centered(Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty)
          Row(
            children: [
              Expanded(
                  child: Text(translate(title),
                      style: HomeStyle.heading(context))),
              ...?titleSuffix
            ],
          ).marginOnly(left: 4, top: 4, bottom: 8),
        SettingGroup(children: children),
      ],
    )).marginOnly(top: 2, bottom: 20);
  }
}

// The column the title and the groups of a page are in.
Widget _centered(Widget child) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _kCardMaxWidth + 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    );

// Upstream always asks for administrator rights before these pages can be
// used. Here only a PIN keeps them locked, or an administrator who disabled
// the PIN.
bool settingsLockedAtFirst() =>
    !isWeb &&
    bind.mainIsInstalled() &&
    (isUnlockPinDisabled() || bind.mainGetUnlockPin().isNotEmpty);

Widget _switchRow(
    BuildContext context, String label, bool value, VoidCallback? onTap,
    {bool? enabled,
    bool indented = false,
    Widget? labelSuffix,
    String? note}) {
  final canChange = enabled ?? onTap != null;
  return GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: SettingRow(
      label: translate(label),
      labelSuffix: labelSuffix,
      note: note == null ? null : Text(translate(note)),
      enabled: canChange,
      indented: indented,
      trailing: _MacSwitch(value: value, enabled: true),
    ),
  );
}

Widget _macSwitchButton(
        {required bool value, required ValueChanged<bool>? onChanged}) =>
    GestureDetector(
      onTap: onChanged == null ? null : () => onChanged(!value),
      child: _MacSwitch(value: value, enabled: onChanged != null),
    );

// [choices] are the values with the keys of their labels.
Widget _choiceRow(String label, Map<String, String> choices, String current,
    void Function(String)? onChanged) {
  return SettingRow(
    label: translate(label),
    trailing: PopupSelect(
      keys: choices.keys.toList(),
      labels: choices.values.map(translate).toList(),
      current: current,
      onChanged: onChanged,
    ),
  );
}

// The on/off control of a settings row, drawn like a macOS switch. Taps are
// handled by the row around it.
class _MacSwitch extends StatelessWidget {
  final bool value;
  final bool enabled;

  const _MacSwitch({required this.value, required this.enabled});

  @override
  Widget build(BuildContext context) {
    const width = 34.0;
    const height = 20.0;
    const inset = 2.0;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: width,
          height: height,
          padding: const EdgeInsets.all(inset),
          decoration: BoxDecoration(
            color: value ? _accentColor : MyTheme.color(context).border,
            borderRadius: BorderRadius.circular(height / 2),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 150),
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: height - inset * 2,
              height: height - inset * 2,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                      color: Colors.black26,
                      blurRadius: 2,
                      offset: Offset(0, 1)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ignore: non_constant_identifier_names
Widget _OptionCheckBox(
  BuildContext context,
  String label,
  String key, {
  Function(bool)? update,
  bool reverse = false,
  bool enabled = true,
  Icon? checkedIcon,
  bool? fakeValue,
  bool isServer = true,
  bool indented = false,
  bool Function()? optGetter,
  Future<void> Function(String, bool)? optSetter,
  // Optional widget rendered between the label and the trailing space.
  Widget? trailing,
  String? note,
}) {
  getOpt() => optGetter != null
      ? optGetter()
      : (isServer
          ? mainGetBoolOptionSync(key)
          : mainGetLocalBoolOptionSync(key));
  bool value = getOpt();
  final isOptFixed = isOptionFixed(key);
  if (reverse) value = !value;
  var ref = value.obs;
  onChanged(option) async {
    if (option != null) {
      if (reverse) option = !option;
      final setter =
          optSetter ?? (isServer ? mainSetBoolOption : mainSetLocalBoolOption);
      await setter(key, option);
      final readOption = getOpt();
      if (reverse) {
        ref.value = !readOption;
      } else {
        ref.value = readOption;
      }
      update?.call(readOption);
    }
  }

  if (fakeValue != null) {
    ref.value = fakeValue;
    enabled = false;
  }

  return Obx(() => _switchRow(
        context,
        label,
        ref.value,
        enabled && !isOptFixed ? () => onChanged(!ref.value) : null,
        indented: indented,
        labelSuffix:
            trailing ?? (ref.value ? checkedIcon?.marginOnly(left: 5) : null),
        note: note,
      ));
}

class WaylandCard extends StatefulWidget {
  const WaylandCard({Key? key}) : super(key: key);

  @override
  State<WaylandCard> createState() => _WaylandCardState();
}

class _WaylandCardState extends State<WaylandCard> {
  final restoreTokenKey = 'wayland-restore-token';
  static const _kClearShortcutsInhibitorEventKey =
      'clear-gnome-shortcuts-inhibitor-permission-res';
  final _clearShortcutsInhibitorFailedMsg = ''.obs;
  // Don't show the shortcuts permission reset button for now.
  // Users can change it manually:
  //   "Settings" -> "Apps" -> "RustDesk" -> "Permissions" -> "Inhibit Shortcuts".
  // For resetting(clearing) the permission from the portal permission store, you can
  // use (replace <desktop-id> with the RustDesk desktop file ID):
  //   busctl --user call org.freedesktop.impl.portal.PermissionStore \
  //   /org/freedesktop/impl/portal/PermissionStore org.freedesktop.impl.portal.PermissionStore \
  //   DeletePermission sss "gnome" "shortcuts-inhibitor" "<desktop-id>"
  // On a native install this is typically "rustdesk.desktop"; on Flatpak it is usually
  // the exported desktop ID derived from the Flatpak app-id (e.g. "com.rustdesk.RustDesk.desktop").
  //
  // We may add it back in the future if needed.
  final showResetInhibitorPermission = false;

  @override
  void initState() {
    super.initState();
    if (showResetInhibitorPermission) {
      platformFFI.registerEventHandler(
          _kClearShortcutsInhibitorEventKey, _kClearShortcutsInhibitorEventKey,
          (evt) async {
        if (!mounted) return;
        if (evt['success'] == true) {
          setState(() {});
        } else {
          _clearShortcutsInhibitorFailedMsg.value =
              evt['msg'] as String? ?? 'Unknown error';
        }
      });
    }
  }

  @override
  void dispose() {
    if (showResetInhibitorPermission) {
      platformFFI.unregisterEventHandler(
          _kClearShortcutsInhibitorEventKey, _kClearShortcutsInhibitorEventKey);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return futureBuilder(
      future: bind.mainHandleWaylandScreencastRestoreToken(
          key: restoreTokenKey, value: "get"),
      hasData: (restoreToken) {
        final hasShortcutsPermission = showResetInhibitorPermission &&
            bind.mainGetCommonSync(
                    key: "has-gnome-shortcuts-inhibitor-permission") ==
                "true";

        final children = [
          if (isLinux &&
              bind.mainIsInstalled() &&
              !bind.isOutgoingOnly() &&
              !bind.isDisableSettings() &&
              bind.mainGetCommonSync(key: 'is-drm-capture-supported') ==
                  'true') ...[
            _OptionCheckBox(
                context, 'Use DRM screen capture', kOptionAllowDrmCapture),
            SettingBlock(child: Text(translate('drm-capture-tip'))),
          ],
          if (restoreToken.isNotEmpty)
            _buildClearScreenSelection(context, restoreToken),
          if (hasShortcutsPermission)
            _buildClearShortcutsInhibitorPermission(context),
        ];
        return Offstage(
          offstage: children.isEmpty,
          child: _Card(title: 'Wayland', children: children),
        );
      },
    );
  }

  Widget _buildClearScreenSelection(BuildContext context, String restoreToken) {
    onConfirm() async {
      final msg = await bind.mainHandleWaylandScreencastRestoreToken(
          key: restoreTokenKey, value: "clear");
      gFFI.dialogManager.dismissAll();
      if (msg.isNotEmpty) {
        msgBox(gFFI.sessionId, 'custom-nocancel', 'Error', msg, '',
            gFFI.dialogManager);
      } else {
        setState(() {});
      }
    }

    showConfirmMsgBox() => msgBoxCommon(
            gFFI.dialogManager,
            'Confirmation',
            Text(
              translate('confirm_clear_Wayland_screen_selection_tip'),
            ),
            [
              dialogButton('OK', onPressed: onConfirm),
              dialogButton('Cancel',
                  onPressed: () => gFFI.dialogManager.dismissAll())
            ]);

    return _Button(
      'Clear Wayland screen selection',
      showConfirmMsgBox,
      tip: 'clear_Wayland_screen_selection_tip',
      color: Theme.of(context).colorScheme.error,
    );
  }

  Widget _buildClearShortcutsInhibitorPermission(BuildContext context) {
    onConfirm() {
      _clearShortcutsInhibitorFailedMsg.value = '';
      bind.mainSetCommon(
          key: "clear-gnome-shortcuts-inhibitor-permission", value: "");
      gFFI.dialogManager.dismissAll();
    }

    showConfirmMsgBox() => msgBoxCommon(
            gFFI.dialogManager,
            'Confirmation',
            Text(
              translate('confirm-clear-shortcuts-inhibitor-permission-tip'),
            ),
            [
              dialogButton('OK', onPressed: onConfirm),
              dialogButton('Cancel',
                  onPressed: () => gFFI.dialogManager.dismissAll())
            ]);

    return Column(children: [
      Obx(
        () => _clearShortcutsInhibitorFailedMsg.value.isEmpty
            ? Offstage()
            : Align(
                alignment: Alignment.topLeft,
                child: Text(_clearShortcutsInhibitorFailedMsg.value,
                        style: DefaultTextStyle.of(context)
                            .style
                            .copyWith(color: Colors.red))
                    .marginOnly(bottom: 10.0)),
      ),
      _Button(
        'Reset keyboard shortcuts permission',
        showConfirmMsgBox,
        tip: 'clear-shortcuts-inhibitor-permission-tip',
        color: Theme.of(context).colorScheme.error,
      ),
    ]);
  }
}

// ignore: non_constant_identifier_names
Widget _Button(String label, Function() onPressed, {String? tip, Color? color}) {
  final button = SettingButton(
      label: translate(label), onPressed: () => onPressed(), color: color);
  return SettingBlock(
    child: Align(
      alignment: Alignment.centerLeft,
      child: tip == null
          ? button
          : Tooltip(message: translate(tip), child: button),
    ),
  );
}

// ignore: non_constant_identifier_names
Widget _SubLabeledWidget(BuildContext context, String label, Widget child,
    {bool enabled = true}) {
  return SettingRow(
    label: translate(label),
    enabled: enabled,
    indented: true,
    trailing: child,
  );
}

Widget _lock(
  bool locked,
  String label,
  Function() onUnlock,
) {
  return Offstage(
    offstage: !locked,
    child: _Card(title: '', children: [
      SettingRow.link(
        icon: Icons.lock_outline_rounded,
        label: translate(label),
        onTap: () async {
          final unlockPin = bind.mainGetUnlockPin();
          if (unlockPin.isEmpty || isUnlockPinDisabled()) {
            bool checked = await callMainCheckSuperUserPermission();
            if (checked) {
              onUnlock();
            }
          } else {
            checkUnlockPinDialog(unlockPin, onUnlock);
          }
        },
      ),
    ]),
  );
}

_LabeledTextField(
    BuildContext context,
    String label,
    TextEditingController controller,
    String errorText,
    bool enabled,
    bool secure) {
  return Table(
    columnWidths: const {
      0: FixedColumnWidth(150),
      1: FlexColumnWidth(),
    },
    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
    children: [
      TableRow(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Text(
              '${translate(label)}:',
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 16,
                color: disabledTextColor(context, enabled),
              ),
            ),
          ),
          TextField(
            controller: controller,
            enabled: enabled,
            obscureText: secure,
            autocorrect: false,
            decoration: InputDecoration(
              errorText: errorText.isNotEmpty ? errorText : null,
            ),
            style: TextStyle(
              color: disabledTextColor(context, enabled),
            ),
          ).workaroundFreezeLinuxMint(),
        ],
      ),
    ],
  ).marginOnly(bottom: 8);
}

class _CountDownButton extends StatefulWidget {
  _CountDownButton({
    Key? key,
    required this.text,
    required this.second,
    required this.onPressed,
  }) : super(key: key);
  final String text;
  final VoidCallback? onPressed;
  final int second;

  @override
  State<_CountDownButton> createState() => _CountDownButtonState();
}

class _CountDownButtonState extends State<_CountDownButton> {
  bool _isButtonDisabled = false;

  late int _countdownSeconds = widget.second;

  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startCountdownTimer() {
    _timer = Timer.periodic(Duration(seconds: 1), (timer) {
      if (_countdownSeconds <= 0) {
        setState(() {
          _isButtonDisabled = false;
        });
        timer.cancel();
      } else {
        setState(() {
          _countdownSeconds--;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return SettingButton(
      label: _isButtonDisabled ? '$_countdownSeconds s' : translate(widget.text),
      onPressed: _isButtonDisabled
          ? null
          : () {
              widget.onPressed?.call();
              setState(() {
                _isButtonDisabled = true;
                _countdownSeconds = widget.second;
              });
              _startCountdownTimer();
            },
    );
  }
}

// Tappable row that pushes the shortcut configuration page.
class _ShortcutsConfigureRow extends StatelessWidget {
  // ignore: unused_element
  const _ShortcutsConfigureRow({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return SettingRow.link(
      label: translate('Configure shortcuts...'),
      onTap: () {
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => const DesktopKeyboardShortcutsPage(),
        ));
      },
    );
  }
}

//#endregion

//#region dialogs

void changeSocks5Proxy() async {
  var socks = await bind.mainGetSocks();

  String proxy = '';
  String proxyMsg = '';
  String username = '';
  String password = '';
  if (socks.length == 3) {
    proxy = socks[0];
    username = socks[1];
    password = socks[2];
  }
  var proxyController = TextEditingController(text: proxy);
  var userController = TextEditingController(text: username);
  var pwdController = TextEditingController(text: password);
  RxBool obscure = true.obs;

  // proxy settings
  // The following option is a not real key, it is just used for custom client advanced settings.
  const String optionProxyUrl = "proxy-url";
  final isOptFixed = isOptionFixed(optionProxyUrl);

  var isInProgress = false;
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      setState(() {
        proxyMsg = '';
        isInProgress = true;
      });
      cancel() {
        setState(() {
          isInProgress = false;
        });
      }

      proxy = proxyController.text.trim();
      username = userController.text.trim();
      password = pwdController.text.trim();

      if (proxy.isNotEmpty) {
        String domainPort = proxy;
        if (domainPort.contains('://')) {
          domainPort = domainPort.split('://')[1];
        }
        proxyMsg = translate(await bind.mainTestIfValidServer(
            server: domainPort, testWithProxy: false));
        if (proxyMsg.isEmpty) {
          // ignore
        } else {
          cancel();
          return;
        }
      }
      await bind.mainSetSocks(
          proxy: proxy, username: username, password: password);
      close();
    }

    return CustomAlertDialog(
      title: Text(translate('Socks5/Http(s) Proxy')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 500),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (!isMobile)
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 140),
                    child: Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          children: [
                            Text(
                              translate('Server'),
                            ).marginOnly(right: 4),
                            Tooltip(
                              waitDuration: Duration(milliseconds: 0),
                              message: translate("default_proxy_tip"),
                              child: Icon(
                                Icons.help_outline_outlined,
                                size: 16,
                                color: Theme.of(context)
                                    .textTheme
                                    .titleLarge
                                    ?.color
                                    ?.withOpacity(0.5),
                              ),
                            ),
                          ],
                        )).marginOnly(right: 10),
                  ),
                Expanded(
                  child: TextField(
                    decoration: InputDecoration(
                      errorText: proxyMsg.isNotEmpty ? proxyMsg : null,
                      labelText: isMobile ? translate('Server') : null,
                      helperText:
                          isMobile ? translate("default_proxy_tip") : null,
                      helperMaxLines: isMobile ? 3 : null,
                    ),
                    controller: proxyController,
                    autofocus: true,
                    enabled: !isOptFixed,
                  ).workaroundFreezeLinuxMint(),
                ),
              ],
            ).marginOnly(bottom: 8),
            Row(
              children: [
                if (!isMobile)
                  ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 140),
                      child: Text(
                        '${translate("Username")}:',
                        textAlign: TextAlign.right,
                      ).marginOnly(right: 10)),
                Expanded(
                  child: TextField(
                    controller: userController,
                    decoration: InputDecoration(
                      labelText: isMobile ? translate('Username') : null,
                    ),
                    enabled: !isOptFixed,
                  ).workaroundFreezeLinuxMint(),
                ),
              ],
            ).marginOnly(bottom: 8),
            Row(
              children: [
                if (!isMobile)
                  ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 140),
                      child: Text(
                        '${translate("Password")}:',
                        textAlign: TextAlign.right,
                      ).marginOnly(right: 10)),
                Expanded(
                  child: Obx(() => TextField(
                        obscureText: obscure.value,
                        decoration: InputDecoration(
                            labelText: isMobile ? translate('Password') : null,
                            suffixIcon: IconButton(
                                onPressed: () => obscure.value = !obscure.value,
                                icon: Icon(obscure.value
                                    ? Icons.visibility_off
                                    : Icons.visibility))),
                        controller: pwdController,
                        enabled: !isOptFixed,
                        maxLength: bind.mainMaxEncryptLen(),
                      ).workaroundFreezeLinuxMint()),
                ),
              ],
            ),
            // NOT use Offstage to wrap LinearProgressIndicator
            if (isInProgress)
              const LinearProgressIndicator().marginOnly(top: 8),
          ],
        ),
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        if (!isOptFixed) dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

//#endregion
