import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ui/offline_html_viewport.dart';

void main() {
  test('use mobile width despite a wide asset or a phone-sized viewport', () {
    expect(
      OfflineHtmlViewport.desktop({
        'viewport': 358,
        'layoutWidth': 358,
        'declaredWidth': 390,
        'scrollWidth': 1720,
      }),
      isNull,
    );
    expect(
      OfflineHtmlViewport.desktop({'viewport': 358, 'layoutWidth': 359}),
      isNull,
    );
  });

  test(
    'fit a fixed three-column desktop layout without hardcoding its size',
    () {
      final counter = OfflineHtmlViewport.desktop({
        'viewport': 390,
        'declaredWidth': 800,
        'layoutWidth': 800,
      })!;
      expect(counter.width, 800);
      expect(counter.inlineHeight(390), closeTo(219.375, 0.01));
      final alreadyWide = OfflineHtmlViewport.desktop({
        'viewport': 844,
        'declaredWidth': 800,
        'layoutWidth': 844,
      })!;
      expect(alreadyWide.width, 800);

      final differentPage = OfflineHtmlViewport.desktop({
        'viewport': 390,
        'layoutWidth': 1120,
        'declaredHeight': 640,
      })!;
      expect(differentPage.width, 1120);
      expect(differentPage.inlineHeight(420), 240);
      expect(differentPage.inlineHeight(1280), 640);
    },
  );
}
