// Not in upstream RustDesk. The groups, rows and small controls of the settings
// page, in the looks of the home page.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show WorkaroundFreezeLinuxMint;
import 'package:flutter_hbb/desktop/widgets/home_style.dart';

const _controlHeight = 30.0;
const _controlRadius = 8.0;
const _rowPadding = 16.0;

/// A rounded box of rows with a thin line between them.
class SettingGroup extends StatelessWidget {
  final List<Widget> children;
  const SettingGroup({Key? key, required this.children}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      clipBehavior: Clip.antiAlias,
      color: theme.brightness == Brightness.dark
          ? theme.cardColor
          : const Color(0xFFFAFAFB),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: HomeStyle.border(context)),
      ),
      child: Theme(
        data: theme.copyWith(
          colorScheme:
              theme.colorScheme.copyWith(primary: theme.colorScheme.secondary),
          sliderTheme: const SliderThemeData(
            trackHeight: 3,
            thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: RoundSliderOverlayShape(overlayRadius: 12),
            activeTickMarkColor: Colors.transparent,
            inactiveTickMarkColor: Colors.transparent,
          ),
          inputDecorationTheme: _inputTheme(context),
        ),
        child:
            DividedColumn(color: HomeStyle.border(context), children: children),
      ),
    );
  }
}

InputDecorationTheme _inputTheme(BuildContext context) {
  final theme = Theme.of(context);
  border(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(_controlRadius),
      borderSide: BorderSide(color: color));
  return InputDecorationTheme(
    filled: true,
    isDense: true,
    fillColor: theme.scaffoldBackgroundColor,
    enabledBorder: border(HomeStyle.border(context)),
    disabledBorder: border(HomeStyle.border(context)),
    focusedBorder: border(theme.colorScheme.secondary),
  );
}

/// A column with a line between the children that take up space: many settings
/// are there but hidden.
class DividedColumn extends Flex {
  final Color color;
  const DividedColumn({Key? key, required this.color, super.children})
      : super(
          key: key,
          direction: Axis.vertical,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
        );

  @override
  RenderFlex createRenderObject(BuildContext context) => RenderDividedColumn(
      color: color, textDirection: getEffectiveTextDirection(context));

  @override
  void updateRenderObject(
      BuildContext context, covariant RenderDividedColumn renderObject) {
    super.updateRenderObject(context, renderObject);
    renderObject.color = color;
  }
}

class RenderDividedColumn extends RenderFlex {
  RenderDividedColumn({required Color color, super.textDirection})
      : _color = color,
        super(
          direction: Axis.vertical,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
        );

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  /// Where the lines are, from the top.
  List<double> get dividers {
    final tops = <double>[];
    var child = firstChild;
    while (child != null) {
      final data = child.parentData as FlexParentData;
      if (child.size.height > 0) tops.add(data.offset.dy);
      child = data.nextSibling;
    }
    return tops.skip(1).toList();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final paint = Paint()..color = _color;
    for (final y in dividers) {
      context.canvas.drawRect(
          Rect.fromLTWH(
              offset.dx + _rowPadding, offset.dy + y, size.width - _rowPadding, 1),
          paint);
    }
  }
}

/// The name of a setting on the left, its control on the right.
class SettingRow extends StatelessWidget {
  final String label;
  final IconData? icon;
  // Next to the label, such as an icon with a hint.
  final Widget? labelSuffix;
  // Smaller, below the label.
  final Widget? note;
  final Widget? trailing;
  final bool enabled;
  final bool indented;
  final VoidCallback? onTap;

  const SettingRow(
      {Key? key,
      required this.label,
      this.icon,
      this.labelSuffix,
      this.note,
      this.trailing,
      this.enabled = true,
      this.indented = false,
      this.onTap})
      : super(key: key);

  /// Opens something else: the whole row is the button.
  SettingRow.link(
      {Key? key,
      required String label,
      IconData? icon,
      Widget? value,
      bool enabled = true,
      required VoidCallback onTap})
      : this(
          key: key,
          label: label,
          icon: icon,
          enabled: enabled,
          onTap: onTap,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (value != null) Flexible(child: value),
              const _Chevron(),
            ],
          ),
        );

  @override
  Widget build(BuildContext context) {
    final text = Text(label,
        style: TextStyle(fontSize: 14, color: HomeStyle.text(context)));
    final trailing = this.trailing;
    Widget row = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: EdgeInsets.fromLTRB(
          indented ? _rowPadding * 2 : _rowPadding, 7, _rowPadding, 7),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 19, color: HomeStyle.muted(context)),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (labelSuffix == null)
                  text
                else
                  Row(children: [Flexible(child: text), labelSuffix!]),
                if (note != null)
                  DefaultTextStyle.merge(
                    style: TextStyle(
                        fontSize: 12.5, color: HomeStyle.muted(context)),
                    child: Padding(
                        padding: const EdgeInsets.only(top: 3), child: note),
                  ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 16),
            ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: trailing),
          ],
        ],
      ),
    );
    if (!enabled) row = Opacity(opacity: 0.45, child: row);
    if (onTap == null) return row;
    return InkWell(
      onTap: enabled ? onTap : null,
      hoverColor: HomeStyle.hover(context),
      child: row,
    );
  }
}

class _Chevron extends StatelessWidget {
  const _Chevron();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: Icon(Icons.chevron_right_rounded,
            size: 20, color: HomeStyle.muted(context)),
      );
}

/// Anything in a group that is not a row.
class SettingBlock extends StatelessWidget {
  final Widget child;
  const SettingBlock({Key? key, required this.child}) : super(key: key);

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: _rowPadding, vertical: 10),
      child: child);
}

class SettingButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final Color? color;
  const SettingButton(
      {Key? key, required this.label, required this.onPressed, this.color})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(_controlRadius),
      side: BorderSide(color: HomeStyle.border(context)),
    );
    return TextButton(
      onPressed: onPressed,
      style: ButtonStyle(
        minimumSize: const MaterialStatePropertyAll(Size(64, _controlHeight)),
        maximumSize:
            const MaterialStatePropertyAll(Size.fromHeight(_controlHeight)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        padding: const MaterialStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 14)),
        shape: MaterialStatePropertyAll(shape),
        backgroundColor:
            MaterialStatePropertyAll(Theme.of(context).scaffoldBackgroundColor),
        foregroundColor:
            MaterialStatePropertyAll(color ?? HomeStyle.text(context)),
        overlayColor: MaterialStatePropertyAll(HomeStyle.hover(context)),
        textStyle: const MaterialStatePropertyAll(
            TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
      ),
      child: Opacity(
          opacity: onPressed == null ? 0.45 : 1,
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
    );
  }
}

/// A short text field, for a number.
class SettingField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final List<TextInputFormatter> formatters;
  const SettingField(
      {Key? key,
      required this.controller,
      required this.hint,
      required this.onChanged,
      this.enabled = true,
      this.formatters = const []})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 84,
      child: TextField(
        controller: controller,
        enabled: enabled,
        onChanged: onChanged,
        inputFormatters: formatters,
        textAlign: TextAlign.center,
        textAlignVertical: TextAlignVertical.center,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 8, vertical: 11),
        ),
      ).workaroundFreezeLinuxMint(),
    );
  }
}

/// The present choice, which opens the list of all of them.
class PopupSelect extends StatefulWidget {
  final List<String> keys;
  final List<String> labels;
  final String current;
  final ValueChanged<String>? onChanged;
  // Fills the width, as a field of a dialog.
  final bool expanded;

  const PopupSelect(
      {Key? key,
      required this.keys,
      required this.labels,
      required this.current,
      required this.onChanged,
      this.expanded = false})
      : super(key: key);

  @override
  State<PopupSelect> createState() => _PopupSelectState();
}

class _PopupSelectState extends State<PopupSelect> {
  late int _index = _indexOf(widget.current);

  int _indexOf(String key) {
    final i = widget.keys.indexOf(key);
    return i < 0 ? 0 : i;
  }

  @override
  void didUpdateWidget(PopupSelect oldWidget) {
    super.didUpdateWidget(oldWidget);
    _index = _indexOf(widget.current);
  }

  Future<void> _open() async {
    final button = context.findRenderObject() as RenderBox;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
    final rect =
        button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
    final picked = await showChoices(
      context,
      labels: widget.labels,
      selected: _index,
      position: RelativeRect.fromRect(
          Rect.fromLTRB(rect.left, rect.bottom + 4, rect.right, rect.bottom + 4),
          Offset.zero & overlay.size),
      minWidth: rect.width,
      maxWidth: widget.expanded ? rect.width : 360,
    );
    if (picked == null || !mounted || picked == _index) return;
    setState(() => _index = picked);
    widget.onChanged?.call(widget.keys[picked]);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    final expanded = widget.expanded;
    final radius = BorderRadius.circular(_controlRadius);
    final label = Text(
      _index < widget.labels.length ? widget.labels[_index] : '',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontSize: expanded ? 14 : 13, color: HomeStyle.text(context)),
    );
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: HomeStyle.border(context)),
        ),
        child: InkWell(
          onTap: enabled ? _open : null,
          borderRadius: radius,
          hoverColor: HomeStyle.hover(context),
          child: Container(
            height: expanded ? 38 : _controlHeight,
            padding: const EdgeInsets.only(left: 12, right: 6),
            child: Row(
              mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
              children: [
                if (expanded) Expanded(child: label) else Flexible(child: label),
                const SizedBox(width: 6),
                Icon(Icons.unfold_more_rounded,
                    size: 16, color: HomeStyle.muted(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Lists [labels] and returns the index of the one that is picked.
Future<int?> showChoices(
  BuildContext context, {
  required List<String> labels,
  required int selected,
  required RelativeRect position,
  double minWidth = 0,
  double maxWidth = 360,
}) {
  return showMenu<int>(
    context: context,
    position: position,
    constraints: BoxConstraints(
        minWidth: minWidth,
        maxWidth: maxWidth < minWidth ? minWidth : maxWidth,
        maxHeight: 380),
    items: [
      for (var i = 0; i < labels.length; i++)
        _ChoiceEntry(index: i, label: labels[i], selected: i == selected),
    ],
  );
}

class _ChoiceEntry extends PopupMenuEntry<int> {
  final int index;
  final String label;
  final bool selected;
  const _ChoiceEntry(
      {required this.index, required this.label, required this.selected});

  @override
  double get height => 32;

  @override
  bool represents(int? value) => value == index;

  @override
  State<_ChoiceEntry> createState() => _ChoiceEntryState();
}

class _ChoiceEntryState extends State<_ChoiceEntry> {
  @override
  void initState() {
    super.initState();
    if (!widget.selected) return;
    // A long list opens at the present choice.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Scrollable.ensureVisible(context, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(6);
    return Semantics(
      selected: widget.selected,
      button: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: InkWell(
          autofocus: widget.selected,
          onTap: () => Navigator.pop(context, widget.index),
          borderRadius: radius,
          hoverColor: HomeStyle.selected(context),
          focusColor: HomeStyle.hover(context),
          child: SizedBox(
            height: widget.height,
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: widget.selected
                      ? Icon(Icons.check_rounded,
                          size: 16, color: HomeStyle.text(context))
                      : null,
                ),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5, color: HomeStyle.text(context)),
                  ),
                ),
                const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
