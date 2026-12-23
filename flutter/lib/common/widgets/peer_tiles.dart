// Not in upstream RustDesk. The parts that show a peer on the home page of the
// computer and in the device list of the phone.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_hbb/common/widgets/peer_cover.dart';
import 'package:flutter_hbb/models/peer_model.dart';

const kOnlineColor = Color(0xFF22C55E);

String peerDisplayName(Peer peer) => peer.alias.isNotEmpty
    ? peer.alias
    : peer.hostname.isNotEmpty
        ? peer.hostname
        : formatID(peer.id);

bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

/// Mutes the cover of a peer that is offline: 35% of the colors, 90% bright.
// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
Widget muteOffline(bool online, Widget child) => online
    ? child
    : ColorFiltered(
        colorFilter: const ColorFilter.matrix(<double>[
          0.439, 0.418, 0.042, 0, 0, //
          0.124, 0.733, 0.042, 0, 0,
          0.124, 0.418, 0.357, 0, 0,
          0, 0, 0, 1, 0,
        ]),
        child: child,
      );

// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class PeerPlatformIcon extends StatelessWidget {
  final String platform;
  final double size;
  final bool muted;

  const PeerPlatformIcon(
      {Key? key, required this.platform, this.size = 24, this.muted = false})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final color = muted ? const Color(0xFFA1A7B0) : MyTheme.accent;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.28),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(color, Colors.white, 0.22)!, color],
        ),
      ),
      child: platform.isEmpty
          ? Icon(Icons.desktop_windows_rounded,
              size: size * 0.56, color: Colors.white)
          : getPlatformImage(platform, size: size * 0.56),
    );
  }
}

// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class PeerStatusPill extends StatelessWidget {
  final bool online;
  final bool dense;

  const PeerStatusPill({Key? key, required this.online, this.dense = false})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    // The dense one lies on a cover, which looks the same in both themes.
    final light = _isDark(context) && !dense;
    final background = !online
        ? Theme.of(context).colorScheme.background
        : light
            ? const Color(0xFFF2F3F5)
            : const Color(0xFF16181D);
    final foreground = !online
        ? Theme.of(context).textTheme.titleLarge?.color?.withOpacity(0.6)
        : light
            ? const Color(0xFF141518)
            : Colors.white;
    return Container(
      padding: dense
          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2)
          : const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(99),
        border:
            online ? null : Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: dense ? 5 : 7,
            height: dense ? 5 : 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: online ? kOnlineColor : const Color(0xFFA1A7B0),
            ),
          ),
          SizedBox(width: dense ? 4 : 6),
          Text(
            translate(online ? 'Online' : 'Offline'),
            style: TextStyle(
              fontSize: dense ? 10 : 12,
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

/// A peer in the device list of the phone.
// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class PeerCoverTile extends StatelessWidget {
  final Peer peer;
  final bool hideUsername;
  final String note;
  final List<Color> tagColors;
  final bool hasPassword;
  final Widget trailing;

  const PeerCoverTile(
      {Key? key,
      required this.peer,
      this.hideUsername = false,
      this.note = '',
      this.tagColors = const [],
      this.hasPassword = false,
      required this.trailing})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).textTheme.titleLarge?.color;
    final muted = TextStyle(fontSize: 12, color: color?.withOpacity(0.6));
    final details = [
      if (!hideUsername && peer.username.isNotEmpty) peer.username,
      if (peer.alias.isNotEmpty && peer.hostname.isNotEmpty)
        peer.hostname
      else if (peer.alias.isNotEmpty || peer.hostname.isNotEmpty)
        formatID(peer.id),
      if (note.isNotEmpty) note,
    ].join(' · ');
    return Container(
      height: 76,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Stack(
            children: [
              muteOffline(
                peer.online,
                PeerCover(
                    peerId: peer.id,
                    platform: peer.platform,
                    width: 124,
                    height: 76),
              ),
              if (peer.online)
                const Positioned(
                  left: 5,
                  top: 5,
                  child: PeerStatusPill(online: true, dense: true),
                ),
              if (hasPassword)
                const Positioned(
                  right: 6,
                  top: 6,
                  child: Icon(Icons.key, size: 12, color: Colors.white),
                ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        peerDisplayName(peer),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          color: peer.online ? color : color?.withOpacity(0.6),
                        ),
                      ),
                    ),
                    if (tagColors.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: CustomPaint(
                          size: Size(tagColors.length * 4.0 + 2, 6),
                          painter: _TagDots(tagColors),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    PeerPlatformIcon(
                        platform: peer.platform, size: 18, muted: !peer.online),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          trailing,
        ],
      ),
    );
  }
}

// [TagPainter] draws to the left of its origin.
class _TagDots extends TagPainter {
  _TagDots(List<Color> colors) : super(radius: 3, colors: colors);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(size.width + 1, 0);
    super.paint(canvas, size);
  }
}
