import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/utils/macos_subwindow_lifecycle.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MacOSSubWindowLifecycle', () {
    test('restores resumed or inactive when frames are disabled and window is visible',
        () async {
      final applied = <AppLifecycleState>[];
      var framesEnabled = false;
      var visible = true;
      var isKey = true;

      final lifecycle = MacOSSubWindowLifecycle(
        isSupportedPlatform: () => true,
        isFramesEnabled: () => framesEnabled,
        queryVisibility: () async => (visible: visible, isKey: isKey),
        applyLifecycleState: applied.add,
      );

      await lifecycle.syncVisibility();
      expect(applied, [AppLifecycleState.resumed]);

      applied.clear();
      isKey = false;
      await lifecycle.syncVisibility();
      expect(applied, [AppLifecycleState.inactive]);

      applied.clear();
      lifecycle.ensureFramesEnabledIfVisible();
      await Future<void>.delayed(Duration.zero);
      expect(applied, [AppLifecycleState.inactive]);

      applied.clear();
      await lifecycle.handleMethodCallForTest(
        const MethodCall('onWindowVisible', {'isKey': true}),
      );
      expect(applied, [AppLifecycleState.resumed]);

      applied.clear();
      isKey = true;
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await Future<void>.delayed(Duration.zero);
      expect(applied, [AppLifecycleState.resumed]);
    });

    test('does not restore frames when window is hidden, frames already enabled, or unsupported',
        () async {
      final applied = <AppLifecycleState>[];
      var framesEnabled = false;
      var visible = false;
      var supported = true;

      final lifecycle = MacOSSubWindowLifecycle(
        isSupportedPlatform: () => supported,
        isFramesEnabled: () => framesEnabled,
        queryVisibility: () async => (visible: visible, isKey: true),
        applyLifecycleState: applied.add,
      );

      await lifecycle.syncVisibility();
      expect(applied, isEmpty);

      visible = true;
      framesEnabled = true;
      await lifecycle.syncVisibility();
      lifecycle.ensureFramesEnabledIfVisible();
      await lifecycle.handleMethodCallForTest(
        const MethodCall('onWindowVisible', {'isKey': true}),
      );
      expect(applied, isEmpty);

      framesEnabled = false;
      supported = false;
      await lifecycle.syncVisibility();
      expect(applied, isEmpty);
    });
  });

  group('resolveTabPageWidgets', () {
    test('preserves cache on identical list, appends on +1, and replaces on same-length new widget',
        () {
      const pageA = SizedBox(key: ValueKey('a'));
      const pageB = SizedBox(key: ValueKey('b'));
      const pageANew = SizedBox(key: ValueKey('a_new'));

      final initial = <Widget>[pageA];
      final sameRef = resolveTabPageWidgets(initial, [pageA]);
      expect(identical(sameRef, initial), isTrue);

      final appended = resolveTabPageWidgets(initial, [pageA, pageB]);
      expect(identical(appended, initial), isTrue);
      expect(appended, [pageA, pageB]);

      final cleared = resolveTabPageWidgets(appended, const []);
      expect(cleared, isEmpty);

      // Regression for Bug 1: hidden sub-window cache [pageA] reused for new connection [pageANew]
      final replaced = resolveTabPageWidgets(<Widget>[pageA], [pageANew]);
      expect(replaced.length, 1);
      expect(identical(replaced.single, pageANew), isTrue);
      expect(identical(replaced.single, pageA), isFalse);
    });
  });

  group('OverlayDialogManager', () {
    testWidgets('replaces duplicate tag without leaking previous entry',
        (tester) async {
      final manager = OverlayDialogManager();
      final overlayKeyState = OverlayKeyState();
      manager.setOverlayState(overlayKeyState);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Overlay(
              key: overlayKeyState.key,
              initialEntries: [
                OverlayEntry(builder: (_) => const SizedBox.shrink()),
              ],
            ),
          ),
        ),
      );

      final firstFuture = manager.show<String>(
        tag: 'connecting',
        (setState, close, context) => const CustomAlertDialog(
          content: Text('First connecting'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('First connecting'), findsOneWidget);

      final secondFuture = manager.show<String>(
        tag: 'connecting',
        (setState, close, context) => const CustomAlertDialog(
          content: Text('Second error'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1));

      expect(await firstFuture, isNull);
      expect(find.text('First connecting'), findsNothing);
      expect(find.text('Second error'), findsOneWidget);

      manager.dismissAll();
      await tester.pump(const Duration(milliseconds: 1));
      expect(await secondFuture, isNull);
      expect(manager.hasDialogs, isFalse);
      expect(find.text('Second error'), findsNothing);
    });

    testWidgets('defers show when Overlay is not mounted yet and cancels cleanly if dismissed early',
        (tester) async {
      final manager = OverlayDialogManager();
      final overlayKeyState = OverlayKeyState();
      manager.setOverlayState(overlayKeyState);

      // Call before pumpWidget mounts the Overlay.
      final deferredFuture = manager.show<String>(
        tag: 'deferred',
        (setState, close, context) => const CustomAlertDialog(
          content: Text('Deferred dialog'),
        ),
      );
      expect(manager.hasDialogs, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Overlay(
              key: overlayKeyState.key,
              initialEntries: [
                OverlayEntry(builder: (_) => const SizedBox.shrink()),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));

      expect(find.text('Deferred dialog'), findsOneWidget);
      manager.dismissAll();
      await tester.pump(const Duration(milliseconds: 1));
      expect(await deferredFuture, isNull);

      // Now test dismissAll before Overlay mounts: never inserts stale entry.
      final cancelledManager = OverlayDialogManager();
      final cancelledOverlay = OverlayKeyState();
      cancelledManager.setOverlayState(cancelledOverlay);

      final cancelledFuture = cancelledManager.show<String>(
        tag: 'cancelled-early',
        (setState, close, context) => const CustomAlertDialog(
          content: Text('Should not appear'),
        ),
      );
      cancelledManager.dismissAll();
      expect(await cancelledFuture, isNull);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Overlay(
              key: cancelledOverlay.key,
              initialEntries: [
                OverlayEntry(builder: (_) => const SizedBox.shrink()),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1));

      expect(find.text('Should not appear'), findsNothing);
    });
  });
}
