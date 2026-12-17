import 'package:flutter_hbb/common/widgets/app_mode.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('app mode picks the peer resolution nearest to the window', () {
    final resolutions = [
      Resolution(1920, 1080),
      Resolution(1280, 800),
      Resolution(1440, 900),
      Resolution(1024, 768),
    ];
    expect(closestResolution(resolutions, 1450, 880).toString(),
        'Resolution(1440,900)');
    expect(closestResolution(resolutions, 1300, 790).toString(),
        'Resolution(1280,800)');
    // A wide window gets the wide resolution, not the one of the same area.
    expect(closestResolution(resolutions, 1900, 1000).toString(),
        'Resolution(1920,1080)');
    expect(closestResolution(resolutions, 0, 0), isNull);
  });
}
