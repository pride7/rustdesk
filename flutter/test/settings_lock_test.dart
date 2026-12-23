import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  final String pin;
  final bool pinDisabled;
  _Binding({this.pin = '', this.pinDisabled = false});

  @override
  bool mainIsInstalled({dynamic hint}) => true;

  @override
  String mainGetUnlockPin({dynamic hint}) => pin;

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) =>
      key == kOptionDisableUnlockPin && pinDisabled ? 'Y' : '';
}

void main() {
  test('security and network settings are only locked by a PIN', () {
    platformFFI.setBindingForTesting(_Binding());
    expect(settingsLockedAtFirst(), isFalse);

    platformFFI.setBindingForTesting(_Binding(pin: '1234'));
    expect(settingsLockedAtFirst(), isTrue);
  });

  test('they stay locked where an administrator disabled the PIN', () {
    platformFFI.setBindingForTesting(_Binding(pinDisabled: true));
    expect(settingsLockedAtFirst(), isTrue);
  });
}
