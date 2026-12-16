// Not in upstream RustDesk. A visible text box for the phone's own input
// method: the text is composed here, with pinyin, handwriting or voice, and
// sent to the remote computer in one go.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

Future<void> showDraftInput(BuildContext context, FFI ffi) async {
  // The remote page keeps Android's soft keyboard off unless asked for.
  if (isAndroid) await ffi.invokeMethod('enable_soft_keyboard', true);
  if (!context.mounted) return;
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (context) => _DraftSheet(ffi: ffi),
  );
  if (isAndroid) await ffi.invokeMethod('enable_soft_keyboard', false);
}

class _DraftSheet extends StatefulWidget {
  final FFI ffi;
  const _DraftSheet({Key? key, required this.ffi}) : super(key: key);

  @override
  State<_DraftSheet> createState() => _DraftSheetState();
}

class _DraftSheetState extends State<_DraftSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send({bool enter = false}) async {
    final text = _controller.text;
    _controller.clear();
    if (text.isNotEmpty) {
      await bind.sessionInputString(
          sessionId: widget.ffi.sessionId, value: text);
    }
    if (enter) widget.ffi.inputModel.inputKey('VK_RETURN');
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  autofocus: true,
                  minLines: 1,
                  maxLines: 4,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: translate('draft_input_tip'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              IconButton(
                tooltip: translate('Send and press Enter'),
                icon: const Icon(Icons.keyboard_return),
                onPressed: () => _send(enter: true),
              ),
              FilledButton(
                onPressed: _send,
                child: Text(translate('Send')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
