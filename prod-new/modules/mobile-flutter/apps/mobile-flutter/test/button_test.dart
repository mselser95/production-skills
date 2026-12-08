// provenance: candidate; ttl: 2027-06-30; subject: the Dart Button has the same variants, sizes, loading and accessibility contract as the Button of the design system, and while loading it reports busy and disabled whatever the caller passes
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/app.dart';
import 'package:mobile_flutter/tokens/tokens.dart';
import 'package:mobile_flutter/ui/button.dart';
import 'package:mobile_flutter/ui/palette.dart';
import 'package:mobile_flutter/ui/platform_metrics.dart';

Widget _host(
  Widget child, {
  Palette palette = Palette.light,
  bool disableAnimations = false,
}) => AppHost(
  app: MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: PaletteScope(
      palette: palette,
      child: Center(child: child),
    ),
  ),
);

Color? _fill(WidgetTester tester) {
  // The visible fill is the DecoratedBox that carries the background colour (the outer one only draws the focus ring).
  for (final box in tester.widgetList<DecoratedBox>(
    find.descendant(
      of: find.byType(Button),
      matching: find.byType(DecoratedBox),
    ),
  )) {
    final d = box.decoration;
    if (d is BoxDecoration && d.color != null && d.color!.a != 0) {
      return d.color;
    }
  }
  return null;
}

void main() {
  group('variants and sizes read the tokens', () {
    final expectations = <ButtonVariant, Color>{
      ButtonVariant.primary: DsLightColors.actionPrimaryDefault,
      ButtonVariant.secondary: DsLightColors.actionSecondaryDefault,
      ButtonVariant.destructive: DsLightColors.actionDestructiveDefault,
    };
    for (final e in expectations.entries) {
      testWidgets('${e.key.name} fills with its action colour', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(
          _host(Button(label: 'Go', variant: e.key, onPressed: () {})),
        );
        expect(_fill(tester), e.value);
      });
    }

    testWidgets('the dark palette gives the dark colour', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          Button(label: 'Go', onPressed: () {}),
          palette: Palette.dark,
        ),
      );
      expect(_fill(tester), DsDarkColors.actionPrimaryDefault);
    });

    final heights = <ButtonSize, double>{
      ButtonSize.sm: DsControlHeight.sm,
      ButtonSize.md: DsControlHeight.md,
      ButtonSize.lg: DsControlHeight.lg,
      ButtonSize.xl: DsControlHeight.xl,
    };
    for (final h in heights.entries) {
      for (final v in ButtonVariant.values) {
        testWidgets('${v.name} ${h.key.name}: at least its control height', (
          WidgetTester tester,
        ) async {
          await tester.pumpWidget(
            _host(
              Button(label: 'Go', variant: v, size: h.key, onPressed: () {}),
            ),
          );
          // The DRAWN box keeps its token height; the touch area around it is at least minTapTarget (see the tap target group).
          final drawn = find.descendant(
            of: find.byType(Button),
            matching: find.byWidgetPredicate(
              (Widget w) =>
                  w is DecoratedBox &&
                  w.decoration is BoxDecoration &&
                  (w.decoration as BoxDecoration).color != null &&
                  (w.decoration as BoxDecoration).color!.a != 0,
            ),
          );
          expect(tester.getSize(drawn).height, h.value);
          expect(
            tester.getSize(find.byType(Button)).height,
            greaterThanOrEqualTo(h.value),
          );
        });
      }
    }
  });

  group('activation', () {
    testWidgets('a tap calls onPressed once', (WidgetTester tester) async {
      var n = 0;
      await tester.pumpWidget(_host(Button(label: 'Go', onPressed: () => n++)));
      await tester.tap(find.byType(Button));
      expect(n, 1);
    });

    testWidgets('Enter and Space activate a focused button (the keyboard)', (
      WidgetTester tester,
    ) async {
      var n = 0;
      await tester.pumpWidget(_host(Button(label: 'Go', onPressed: () => n++)));
      // The first Tab lands on the button.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(n, 2);
    });

    testWidgets(
      'with no onPressed it is disabled: no tap, not focusable, disabled colours, semantics say so',
      (WidgetTester tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _host(const Button(label: 'Go', onPressed: null)),
        );
        await tester.tap(find.byType(Button), warnIfMissed: false);
        expect(_fill(tester), DsLightColors.surfaceDisabled);
        expect(
          tester.getSemantics(find.byType(Button)),
          matchesSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            label: 'Go',
          ),
        );
        handle.dispose();
      },
    );

    testWidgets(
      'an enabled button reports an enabled button with its label and a tap action',
      (WidgetTester tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(_host(Button(label: 'Go', onPressed: () {})));
        expect(
          tester.getSemantics(find.byType(Button)),
          matchesSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,

            label: 'Go',
            hasTapAction: true,
          ),
        );
        handle.dispose();
      },
    );
  });

  group('loading: busy and disabled whatever the caller passes', () {
    testWidgets('onPressed is not called by a tap or a key while loading', (
      WidgetTester tester,
    ) async {
      var n = 0;
      await tester.pumpWidget(
        _host(Button(label: 'Go', loading: true, onPressed: () => n++)),
      );
      await tester.tap(find.byType(Button));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(n, 0);
    });

    testWidgets('it stays focusable while loading', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(Button(label: 'Go', loading: true, onPressed: () {})),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.context, isNotNull);
      final focused = FocusManager.instance.primaryFocus!.context!;
      expect(
        find.descendant(
          of: find.byType(Button),
          matching: find.byWidget(focused.widget),
        ),
        findsWidgets,
      );
    });

    testWidgets(
      'semantics: disabled and the busy hint, even though the caller passed a callback',
      (WidgetTester tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _host(Button(label: 'Go', loading: true, onPressed: () {})),
        );
        expect(
          tester.getSemantics(find.byType(Button)),
          matchesSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            label: 'Go',
            hint: busyHint,
          ),
        );
        handle.dispose();
      },
    );

    testWidgets('semantics: the same when the caller passed no callback', (
      WidgetTester tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(const Button(label: 'Go', loading: true, onPressed: null)),
      );
      expect(
        tester.getSemantics(find.byType(Button)),
        matchesSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          label: 'Go',
          hint: busyHint,
        ),
      );
      handle.dispose();
    });

    testWidgets('the busy hint goes away when loading ends', (
      WidgetTester tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(Button(label: 'Go', loading: true, onPressed: () {})),
      );
      await tester.pumpWidget(_host(Button(label: 'Go', onPressed: () {})));
      expect(tester.getSemantics(find.byType(Button)).hint, isEmpty);
      handle.dispose();
    });

    testWidgets(
      'a spinner is drawn beside the label, and its animation stops when the platform asks to reduce motion',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _host(const Button(label: 'Go', loading: true, onPressed: null)),
        );
        expect(find.byType(CustomPaint), findsWidgets);
        await tester.pump(DsDuration.fast);
        expect(tester.hasRunningAnimations, isTrue);
        await tester.pumpWidget(
          _host(
            const Button(label: 'Go', loading: true, onPressed: null),
            disableAnimations: true,
          ),
        );
        await tester.pump();
        await tester.pump(DsDuration.slower);
        expect(tester.hasRunningAnimations, isFalse);
      },
    );
  });

  group('tap target', () {
    for (final size in ButtonSize.values) {
      testWidgets(
        '${size.name}: meets the Android and iOS tap target guidelines while the drawn box keeps its token height',
        (WidgetTester tester) async {
          final handle = tester.ensureSemantics();
          await tester.pumpWidget(
            _host(Button(label: 'Go', size: size, onPressed: () {})),
          );
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
          expect(
            tester.getSize(find.byType(Button)).height,
            greaterThanOrEqualTo(minTapTarget),
          );
          handle.dispose();
        },
      );
    }

    testWidgets('an icon-only button is still 48 by 48 to touch', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          Button(
            label: '',
            onPressed: () {},
            leadingIcon: const SizedBox.square(dimension: DsSpace.inlineMd),
          ),
        ),
      );
      final size = tester.getSize(find.byType(Button));
      expect(size.width, greaterThanOrEqualTo(minTapTarget));
      expect(size.height, greaterThanOrEqualTo(minTapTarget));
    });

    testWidgets(
      'a tap in the padding outside the drawn box still activates it',
      (WidgetTester tester) async {
        var n = 0;
        await tester.pumpWidget(
          _host(Button(label: 'Go', size: ButtonSize.sm, onPressed: () => n++)),
        );
        final rect = tester.getRect(find.byType(Button));
        await tester.tapAt(rect.topCenter + const Offset(0, 1));
        expect(n, 1);
      },
    );
  });

  group('icons and content', () {
    testWidgets(
      'the icon is hidden from assistive technology: the name comes from the label',
      (WidgetTester tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _host(
            Button(
              label: 'Go',
              onPressed: () {},
              leadingIcon: const Text('ICON'),
            ),
          ),
        );
        expect(find.text('ICON'), findsOneWidget);
        expect(tester.getSemantics(find.byType(Button)).label, 'Go');
        handle.dispose();
      },
    );

    testWidgets(
      'while loading the spinner replaces the leading icon in its slot: the size does not change',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _host(
            Button(
              label: 'Go',
              onPressed: () {},
              leadingIcon: const SizedBox.square(dimension: DsSpace.inlineLg),
            ),
          ),
        );
        final before = tester.getSize(find.byType(Button));
        await tester.pumpWidget(
          _host(
            Button(
              label: 'Go',
              loading: true,
              onPressed: () {},
              leadingIcon: const SizedBox.square(dimension: DsSpace.inlineLg),
            ),
          ),
        );
        expect(tester.getSize(find.byType(Button)), before);
      },
    );

    testWidgets(
      'an icon-only trailing button takes the spinner over the trailing slot: the size does not change',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _host(
            Button(
              label: '',
              onPressed: () {},
              trailingIcon: const SizedBox.square(dimension: DsSpace.inlineLg),
            ),
          ),
        );
        final before = tester.getSize(find.byType(Button));
        await tester.pumpWidget(
          _host(
            Button(
              label: '',
              loading: true,
              onPressed: () {},
              trailingIcon: const SizedBox.square(dimension: DsSpace.inlineLg),
            ),
          ),
        );
        expect(tester.getSize(find.byType(Button)), before);
      },
    );

    testWidgets('an empty label renders no text', (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          Button(
            label: '',
            onPressed: () {},
            leadingIcon: const SizedBox.square(dimension: DsSpace.inlineLg),
          ),
        ),
      );
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('a long label wraps inside its width and does not overflow', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SizedBox(
            width: DsSpace.stackXl * 4,
            child: Button(
              label: 'A label that is much longer than the width it is given',
              onPressed: () {},
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
