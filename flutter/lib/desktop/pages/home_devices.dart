// Not in upstream RustDesk. The devices on the home page of the regular client:
// the list in the left pane, and the chosen one in the right pane.
import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/view_only_session.dart';
import 'package:flutter_hbb/common/widgets/app_window.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_hbb/common/widgets/peer_cover.dart';
import 'package:flutter_hbb/common/widgets/peer_tab_page.dart';
import 'package:flutter_hbb/common/widgets/peer_tiles.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:window_manager/window_manager.dart';

final homeDevices = HomeDevices();

/// The favorites in the order they were added, then the recent sessions, each
/// device once.
List<Peer> mergeHomeDevices(
    {required List<String> favoriteIds,
    required List<Peer> favorites,
    required List<Peer> recents}) {
  // A recent one is loaded again when it is renamed, a favorite is not.
  final byId = {for (final p in favorites) p.id: p};
  for (final p in recents) {
    final online = p.online || byId[p.id]?.online == true;
    byId[p.id] = p.online == online ? p : (Peer.copy(p)..online = online);
  }
  final ids = {
    ...favoriteIds,
    ...favorites.map((p) => p.id),
    ...recents.map((p) => p.id),
  };
  return [
    for (final id in ids)
      if (byId[id] != null) byId[id]!
  ];
}

class HomeDevices extends ChangeNotifier with WindowListener {
  static const _all = '';
  static const _maxDevices = 100;
  static const _maxQueries = 3;

  List<Peer> _devices = [];
  List<String> _favoriteIds = [];
  // Null until the user picks one: the first device.
  String? _selected;

  Timer? _timer;
  bool _isActive = true;
  DateTime _lastRestore = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isPublicServer = true;
  Set<String> _queried = {};
  DateTime _lastQuery = DateTime.fromMillisecondsSinceEpoch(0);
  int _queries = 0;

  List<Peer> get devices => _devices;

  /// Null shows all devices.
  Peer? get selected {
    if (_selected == _all || _devices.isEmpty) return null;
    return _devices.firstWhere((p) => p.id == _selected,
        orElse: () => _devices.first);
  }

  void select(Peer? peer) {
    _selected = peer?.id ?? _all;
    notifyListeners();
  }

  void start() {
    gFFI.favoritePeersModel.addListener(_merge);
    gFFI.recentPeersModel.addListener(_merge);
    windowManager.addListener(this);
    bind.mainLoadRecentPeers();
    refreshFavorites();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      // The menus of the peer cards do not tell about favorites.
      refreshFavorites();
      _queryOnlines();
    });
    () async {
      _isPublicServer = await bind.mainIsUsingPublicServer();
    }();
  }

  void stop() {
    _timer?.cancel();
    windowManager.removeListener(this);
    gFFI.favoritePeersModel.removeListener(_merge);
    gFFI.recentPeersModel.removeListener(_merge);
  }

  Future<void> refreshFavorites() async {
    final ids = await bind.mainGetFav();
    if (listEquals(ids, _favoriteIds)) return;
    _favoriteIds = ids;
    _merge();
    bind.mainLoadFavPeers();
  }

  void _merge() {
    final favorites = gFFI.favoritePeersModel.peers;
    _devices = mergeHomeDevices(
      favoriteIds: _favoriteIds,
      favorites: favorites.where((p) => _favoriteIds.contains(p.id)).toList(),
      recents: gFFI.recentPeersModel.peers,
    ).take(_maxDevices).toList();
    notifyListeners();
    if (!setEquals(_queried, _devices.map((p) => p.id).toSet())) {
      _queries = 0;
      _lastQuery = DateTime.fromMillisecondsSinceEpoch(0);
      _queryOnlines();
    }
  }

  // As often as the list of peer cards asks, see `_PeersViewState`.
  void _queryOnlines() {
    if (!_isActive || _devices.isEmpty) return;
    if (_isPublicServer && _queries >= _maxQueries) return;
    final now = DateTime.now();
    if (now.difference(_lastQuery) <
        Duration(seconds: _isPublicServer ? 20 : 6)) {
      return;
    }
    _queried = _devices.map((p) => p.id).toSet();
    _lastQuery = now;
    _queries++;
    bind.queryOnlines(ids: _queried.toList(growable: false));
  }

  void _activate() {
    _isActive = true;
    _queries = 0;
    _queryOnlines();
  }

  @override
  void onWindowFocus() => _activate();

  @override
  void onWindowRestore() {
    _lastRestore = DateTime.now();
    _activate();
  }

  // On Windows a window that is restored reports a blur too.
  @override
  void onWindowBlur() => _isActive = isWindows &&
      DateTime.now().difference(_lastRestore) <
          const Duration(milliseconds: 300);
}

class HomeStyle {
  static bool _dark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color _tint(BuildContext context, double opacity) =>
      (_dark(context) ? Colors.white : Colors.black).withOpacity(opacity);

  static Color selected(BuildContext context) =>
      _tint(context, _dark(context) ? 0.10 : 0.08);

  static Color hover(BuildContext context) =>
      _tint(context, _dark(context) ? 0.05 : 0.04);

  static Color border(BuildContext context) => _tint(context, 0.10);

  static Color? text(BuildContext context) =>
      Theme.of(context).textTheme.titleLarge?.color;

  static Color? muted(BuildContext context) => text(context)?.withOpacity(0.55);

  static TextStyle heading(BuildContext context) => TextStyle(
      fontSize: 12, fontWeight: FontWeight.w600, color: muted(context));
}

/// An entry of the left pane, a rounded pill when it is selected.
class HomeSidebarItem extends StatelessWidget {
  final Widget leading;
  final String label;
  final bool selected;
  final bool faded;
  final VoidCallback onTap;
  final GestureTapUpCallback? onSecondaryTapUp;

  const HomeSidebarItem(
      {Key? key,
      required this.leading,
      required this.label,
      required this.onTap,
      this.onSecondaryTapUp,
      this.selected = false,
      this.faded = false})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: Material(
        color: selected ? HomeStyle.selected(context) : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          onSecondaryTapUp: onSecondaryTapUp,
          borderRadius: BorderRadius.circular(8),
          hoverColor: HomeStyle.hover(context),
          child: SizedBox(
            height: 34,
            child: Row(
              children: [
                SizedBox(width: 44, child: Center(child: leading)),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w500 : null,
                      color: faded
                          ? HomeStyle.muted(context)
                          : HomeStyle.text(context),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The list of devices in the left pane. [header] scrolls with it. So does
/// [footer], and then "All devices" too, for a window that is not high enough
/// to keep them in sight.
class HomeDeviceList extends StatefulWidget {
  final List<Widget> header;
  final List<Widget> footer;
  const HomeDeviceList(
      {Key? key, this.header = const [], this.footer = const []})
      : super(key: key);

  @override
  State<HomeDeviceList> createState() => _HomeDeviceListState();
}

class _HomeDeviceListState extends State<HomeDeviceList> {
  final _scrollController = ScrollController();
  String _lastTapped = '';
  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    homeDevices.start();
  }

  @override
  void dispose() {
    homeDevices.stop();
    _scrollController.dispose();
    super.dispose();
  }

  // Unlike `onDoubleTap`, this does not delay the selection.
  void _onTap(Peer peer) {
    final now = DateTime.now();
    final twice = _lastTapped == peer.id &&
        now.difference(_lastTap) < const Duration(milliseconds: 300);
    _lastTapped = twice ? '' : peer.id;
    _lastTap = now;
    if (twice) {
      connectInPeerTab(context, peer, PeerTabIndex.recent);
    } else {
      homeDevices.select(peer);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: homeDevices,
      builder: (context, _) {
        final selected = homeDevices.selected;
        final scrollsAll = widget.footer.isNotEmpty;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: ListView(
                controller: _scrollController,
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  ...widget.header,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 16, 6),
                    child: Text(translate('Devices'),
                        style: HomeStyle.heading(context)),
                  ),
                  for (final peer in homeDevices.devices)
                    _row(peer, peer.id == selected?.id),
                  if (scrollsAll) _allDevices(selected == null),
                  ...widget.footer,
                ],
              ),
            ),
            if (!scrollsAll) _allDevices(selected == null),
          ],
        );
      },
    );
  }

  Widget _allDevices(bool selected) => HomeSidebarItem(
        leading: Icon(Icons.devices_rounded,
            size: 19, color: HomeStyle.muted(context)),
        label: translate('All devices'),
        selected: selected,
        onTap: () => homeDevices.select(null),
      );

  Widget _row(Peer peer, bool selected) {
    return HomeSidebarItem(
      key: ValueKey(peer.id),
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: peer.online ? kOnlineColor : Colors.transparent,
            ),
          ),
          const SizedBox(width: 6),
          PeerPlatformIcon(
              platform: peer.platform, size: 21, muted: !peer.online),
        ],
      ),
      label: peerDisplayName(peer),
      selected: selected,
      faded: !peer.online,
      onTap: () => _onTap(peer),
      onSecondaryTapUp: (d) => _showMenu(context, peer, d.globalPosition),
    );
  }
}

Future<void> _showMenu(BuildContext context, Peer peer, Offset at) async {
  final isRecent = gFFI.recentPeersModel.peers.any((p) => p.id == peer.id);
  await showPeerCardMenu(
    context,
    isRecent
        ? RecentPeerCard(peer: peer, menuPadding: kDesktopMenuPadding)
        : FavoritePeerCard(peer: peer, menuPadding: kDesktopMenuPadding),
    RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
  );
  await homeDevices.refreshFavorites();
}

class HomeRightPane extends StatelessWidget {
  const HomeRightPane({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: ListenableBuilder(
        listenable: homeDevices,
        builder: (context, _) {
          final peer = homeDevices.selected;
          // Const: loading the peers rebuilds this, and the page loads them
          // whenever it is built.
          if (peer == null) return const _AllDevicesPane();
          return _DevicePane(key: ValueKey(peer.id), peer: peer);
        },
      ),
    );
  }
}

const _maxPaneWidth = 980.0;
const _paneTitleStyle = TextStyle(fontSize: 19, fontWeight: FontWeight.w600);

class _AllDevicesPane extends StatelessWidget {
  const _AllDevicesPane();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          alignment: Alignment.centerLeft,
          child: Text(translate('All devices'), style: _paneTitleStyle),
        ),
        const Expanded(
          child: Padding(
            padding: EdgeInsets.only(left: 24),
            child: PeerTabPage(),
          ),
        ),
      ],
    );
  }
}

class _DevicePane extends StatefulWidget {
  final Peer peer;
  const _DevicePane({Key? key, required this.peer}) : super(key: key);

  @override
  State<_DevicePane> createState() => _DevicePaneState();
}

class _DevicePaneState extends State<_DevicePane> {
  final _scrollController = ScrollController();

  Peer get peer => widget.peer;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _connect(
      {bool isFileTransfer = false,
      bool isTerminal = false,
      bool isTcpTunneling = false}) {
    connectInPeerTab(context, peer, PeerTabIndex.recent,
        isFileTransfer: isFileTransfer,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _header()),
        Expanded(
          child: SingleChildScrollView(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _maxPaneWidth),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _DeviceCard(
                      peer: peer,
                      onEnter: _connect,
                      tools: [
                        _Tool(
                            Icons.drive_folder_upload_outlined,
                            'File transfer',
                            () => _connect(isFileTransfer: true)),
                        _Tool(Icons.smart_display_outlined, 'View only',
                            () => connectViewOnly(context, peer.id)),
                        if (!isTerminalMenuHidden())
                          _Tool(Icons.terminal_rounded, 'Terminal',
                              () => _connect(isTerminal: true)),
                        if (peer.platform != kPeerPlatformAndroid &&
                            !isTcpTunnelingMenuHidden())
                          _Tool(
                              Icons.settings_ethernet_rounded,
                              'Port forwarding',
                              () => _connect(isTcpTunneling: true)),
                      ],
                    ),
                    if (peer.platform == kPeerPlatformWindows)
                      _PinnedApps(peerId: peer.id),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _header() {
    final name = peerDisplayName(peer);
    final id = formatID(peer.id);
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      alignment: Alignment.center,
      constraints: const BoxConstraints(maxWidth: _maxPaneWidth + 48),
      child: Row(
        children: [
          // Whether an address is online is not known.
          if (!peer.id.contains(RegExp('[.:]'))) ...[
            PeerStatusPill(online: peer.online),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _paneTitleStyle),
                ),
                const SizedBox(width: 4),
                Builder(builder: (context) {
                  return IconButton(
                    onPressed: () {
                      final box = context.findRenderObject() as RenderBox;
                      _showMenu(context, peer,
                          box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                    },
                    tooltip: translate('More'),
                    iconSize: 20,
                    splashRadius: 17,
                    constraints:
                        const BoxConstraints.tightFor(width: 34, height: 34),
                    padding: EdgeInsets.zero,
                    hoverColor: HomeStyle.hover(context),
                    icon: Icon(Icons.more_horiz_rounded,
                        color: HomeStyle.muted(context)),
                  );
                }),
              ],
            ),
          ),
          if (name != id) ...[
            const SizedBox(width: 12),
            Tooltip(
              message: translate('Copy to clipboard'),
              child: InkWell(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: peer.id));
                  showToast(translate('Copied'));
                },
                borderRadius: BorderRadius.circular(6),
                hoverColor: HomeStyle.hover(context),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: Text(
                      id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13, color: HomeStyle.muted(context)),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Tool {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _Tool(this.icon, this.label, this.onTap);
}

/// The cover, which connects, over the row of tools.
// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class _DeviceCard extends StatefulWidget {
  final Peer peer;
  final VoidCallback onEnter;
  final List<_Tool> tools;
  const _DeviceCard(
      {required this.peer, required this.onEnter, required this.tools});

  @override
  State<_DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<_DeviceCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(dark ? 0.25 : 0.06),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        clipBehavior: Clip.antiAlias,
        color: dark ? theme.cardColor : const Color(0xFFFAFAFB),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: HomeStyle.border(context)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(aspectRatio: 16 / 6.6, child: _cover()),
            _tools(),
          ],
        ),
      ),
    );
  }

  // The picture blurs and grows a little under the mouse.
  Widget _cover() {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: _hovered ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
      child: muteOffline(
        widget.peer.online,
        PeerCover(peerId: widget.peer.id, platform: widget.peer.platform),
      ),
      builder: (context, t, cover) => Stack(
        fit: StackFit.expand,
        children: [
          ClipRect(
            child: Transform.scale(
              scale: 1 + 0.08 * t,
              child: ImageFiltered(
                enabled: t > 0.005,
                imageFilter: ImageFilter.blur(
                    sigmaX: 22 * t, sigmaY: 22 * t, tileMode: TileMode.clamp),
                child: cover,
              ),
            ),
          ),
          // Keeps the text readable on a bright picture.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0x59000000)],
              ),
            ),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: widget.onEnter,
              onHover: (v) => setState(() => _hovered = v),
              hoverColor: Colors.transparent,
              focusColor: Colors.white12,
              child: Align(
                alignment: const Alignment(0, 0.62),
                child: _enter(t),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _enter(double t) {
    final color = Colors.white.withOpacity(0.9 + 0.1 * t);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(width: 10 * t),
        Flexible(
          child: Text(
            translate('Enter desktop'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 17,
              fontWeight: FontWeight.w500,
              letterSpacing: 1,
              shadows: const [
                Shadow(
                    color: Color(0x59000000),
                    blurRadius: 6,
                    offset: Offset(0, 1)),
              ],
            ),
          ),
        ),
        SizedBox(width: 14 + 10 * t),
        CustomPaint(size: const Size(18, 14), painter: _ArrowPainter(color)),
      ],
    );
  }

  Widget _tools() {
    return LayoutBuilder(builder: (context, constraints) {
      final stacked = constraints.maxWidth / widget.tools.length < 118;
      return IntrinsicHeight(
        child: Row(
          children: [
            for (var i = 0; i < widget.tools.length; i++) ...[
              if (i > 0)
                VerticalDivider(
                    width: 1,
                    indent: 12,
                    endIndent: 12,
                    color: HomeStyle.border(context)),
              Expanded(child: _toolButton(widget.tools[i], stacked)),
            ],
          ],
        ),
      );
    });
  }

  Widget _toolButton(_Tool tool, bool stacked) {
    final icon = Icon(tool.icon, size: 19, color: HomeStyle.muted(context));
    final label = Text(
      translate(tool.label),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontSize: stacked ? 12 : 14, color: HomeStyle.text(context)),
    );
    return InkWell(
      onTap: tool.onTap,
      hoverColor: HomeStyle.hover(context),
      child: Padding(
        padding:
            EdgeInsets.symmetric(horizontal: 6, vertical: stacked ? 9 : 14),
        child: stacked
            ? Column(children: [icon, const SizedBox(height: 4), label])
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  icon,
                  const SizedBox(width: 8),
                  Flexible(child: label),
                ],
              ),
      ),
    );
  }
}

// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class _ArrowPainter extends CustomPainter {
  final Color color;
  _ArrowPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final y = size.height / 2;
    canvas.drawLine(Offset(1, y), Offset(size.width - 1, y), paint);
    canvas.drawPath(
      Path()
        ..moveTo(size.width - 6, y - 5)
        ..lineTo(size.width - 1, y)
        ..lineTo(size.width - 6, y + 5),
      paint,
    );
  }

  @override
  bool shouldRepaint(_ArrowPainter old) => old.color != color;
}

class _PinnedApps extends StatefulWidget {
  final String peerId;
  const _PinnedApps({required this.peerId});

  @override
  State<_PinnedApps> createState() => _PinnedAppsState();
}

class _PinnedAppsState extends State<_PinnedApps> {
  String _raw = '';
  Timer? _timer;

  static String _read() => bind.mainGetLocalOption(key: kPinnedAppsOption);

  @override
  void initState() {
    super.initState();
    _raw = _read();
    // Apps are pinned in other windows too.
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    final raw = _read();
    if (raw != _raw) setState(() => _raw = raw);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 10),
            child: Text(translate('Apps'), style: HomeStyle.heading(context)),
          ),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final app in pinnedAppsOf(widget.peerId))
                _AppTile(
                  key: ValueKey(app.key),
                  app: app,
                  onTap: () => openAppWindow(context, widget.peerId, app),
                  onRemove: () async {
                    await setAppPinned(widget.peerId, app, false);
                    _refresh();
                  },
                ),
              _AddAppTile(onTap: () async {
                await pickPeerApp(context, widget.peerId);
                _refresh();
              }),
            ],
          ),
        ],
      ),
    );
  }
}

const _appTileSize = Size(112, 100);
const _appTileRadius = 14.0;

class _AppTile extends StatefulWidget {
  final PeerAppInfo app;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  const _AppTile(
      {Key? key,
      required this.app,
      required this.onTap,
      required this.onRemove})
      : super(key: key);

  @override
  State<_AppTile> createState() => _AppTileState();
}

class _AppTileState extends State<_AppTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: SizedBox.fromSize(
        size: _appTileSize,
        child: Material(
          color: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_appTileRadius),
            side: BorderSide(color: HomeStyle.border(context)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            hoverColor: HomeStyle.hover(context),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    appIcon(widget.app, 40),
                    const SizedBox(height: 9),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        widget.app.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13, color: HomeStyle.text(context)),
                      ),
                    ),
                  ],
                ),
                if (_hovered)
                  Positioned(
                    top: 2,
                    right: 2,
                    child: IconButton(
                      onPressed: widget.onRemove,
                      tooltip: translate('Remove'),
                      iconSize: 14,
                      splashRadius: 11,
                      constraints:
                          const BoxConstraints.tightFor(width: 24, height: 24),
                      padding: EdgeInsets.zero,
                      icon: Icon(Icons.close_rounded,
                          color: HomeStyle.muted(context)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class _AddAppTile extends StatelessWidget {
  final VoidCallback onTap;
  const _AddAppTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DashedBorderPainter(HomeStyle.muted(context)!.withOpacity(0.3)),
      child: SizedBox.fromSize(
        size: _appTileSize,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(_appTileRadius),
          hoverColor: HomeStyle.hover(context),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: HomeStyle.hover(context),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.add_rounded,
                    size: 20, color: HomeStyle.muted(context)),
              ),
              const SizedBox(height: 9),
              Text(
                translate('Add'),
                style: TextStyle(fontSize: 13, color: HomeStyle.muted(context)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class _DashedBorderPainter extends CustomPainter {
  final Color color;
  _DashedBorderPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(0.5),
          const Radius.circular(_appTileRadius)));
    for (final metric in path.computeMetrics()) {
      for (double d = 0; d < metric.length; d += 9) {
        canvas.drawPath(metric.extractPath(d, d + 5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) => old.color != color;
}
