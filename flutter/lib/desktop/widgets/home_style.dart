// Not in upstream RustDesk. The looks shared by the home page, the settings page
// and the menus.
import 'package:flutter/material.dart';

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
