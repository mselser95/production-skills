import 'package:flutter/widgets.dart';

import '../tokens/tokens.dart';

/// The colour roles of one theme, read from the vendored tokens: every colour of the UI comes from here (the guard refuses a raw colour
/// outside tokens/tokens.dart). [Palette.light] and [Palette.dark] are built from the generated classes; [PaletteScope] picks one from the
/// platform brightness and hands it down.
class Palette {
  const Palette._({
    required this.actionDestructiveDefault,
    required this.actionDestructiveDisabled,
    required this.actionDestructiveHover,
    required this.actionDestructivePressed,
    required this.actionPrimaryDefault,
    required this.actionPrimaryDisabled,
    required this.actionPrimaryHover,
    required this.actionPrimaryPressed,
    required this.actionSecondaryDefault,
    required this.actionSecondaryDisabled,
    required this.actionSecondaryHover,
    required this.actionSecondaryPressed,
    required this.borderControl,
    required this.borderDefault,
    required this.borderDisabled,
    required this.borderFocus,
    required this.borderStrong,
    required this.borderSubtle,
    required this.feedbackCautionBg,
    required this.feedbackCautionBorder,
    required this.feedbackCautionText,
    required this.feedbackInfoBg,
    required this.feedbackInfoBorder,
    required this.feedbackInfoText,
    required this.feedbackNegativeBg,
    required this.feedbackNegativeBorder,
    required this.feedbackNegativeText,
    required this.feedbackPositiveBg,
    required this.feedbackPositiveBorder,
    required this.feedbackPositiveText,
    required this.overlayScrim,
    required this.surfaceDisabled,
    required this.surfaceHover,
    required this.surfaceInverse,
    required this.surfaceOverlay,
    required this.surfacePage,
    required this.surfacePressed,
    required this.surfaceRaised,
    required this.surfaceSelected,
    required this.surfaceSunken,
    required this.textCaution,
    required this.textDisabled,
    required this.textInverse,
    required this.textLink,
    required this.textLinkHover,
    required this.textMuted,
    required this.textNegative,
    required this.textOnAction,
    required this.textPositive,
    required this.textPrimary,
    required this.textSecondary,
  });

  final Color actionDestructiveDefault;
  final Color actionDestructiveDisabled;
  final Color actionDestructiveHover;
  final Color actionDestructivePressed;
  final Color actionPrimaryDefault;
  final Color actionPrimaryDisabled;
  final Color actionPrimaryHover;
  final Color actionPrimaryPressed;
  final Color actionSecondaryDefault;
  final Color actionSecondaryDisabled;
  final Color actionSecondaryHover;
  final Color actionSecondaryPressed;
  final Color borderControl;
  final Color borderDefault;
  final Color borderDisabled;
  final Color borderFocus;
  final Color borderStrong;
  final Color borderSubtle;
  final Color feedbackCautionBg;
  final Color feedbackCautionBorder;
  final Color feedbackCautionText;
  final Color feedbackInfoBg;
  final Color feedbackInfoBorder;
  final Color feedbackInfoText;
  final Color feedbackNegativeBg;
  final Color feedbackNegativeBorder;
  final Color feedbackNegativeText;
  final Color feedbackPositiveBg;
  final Color feedbackPositiveBorder;
  final Color feedbackPositiveText;
  final Color overlayScrim;
  final Color surfaceDisabled;
  final Color surfaceHover;
  final Color surfaceInverse;
  final Color surfaceOverlay;
  final Color surfacePage;
  final Color surfacePressed;
  final Color surfaceRaised;
  final Color surfaceSelected;
  final Color surfaceSunken;
  final Color textCaution;
  final Color textDisabled;
  final Color textInverse;
  final Color textLink;
  final Color textLinkHover;
  final Color textMuted;
  final Color textNegative;
  final Color textOnAction;
  final Color textPositive;
  final Color textPrimary;
  final Color textSecondary;

  static const Palette light = Palette._(
    actionDestructiveDefault: DsLightColors.actionDestructiveDefault,
    actionDestructiveDisabled: DsLightColors.actionDestructiveDisabled,
    actionDestructiveHover: DsLightColors.actionDestructiveHover,
    actionDestructivePressed: DsLightColors.actionDestructivePressed,
    actionPrimaryDefault: DsLightColors.actionPrimaryDefault,
    actionPrimaryDisabled: DsLightColors.actionPrimaryDisabled,
    actionPrimaryHover: DsLightColors.actionPrimaryHover,
    actionPrimaryPressed: DsLightColors.actionPrimaryPressed,
    actionSecondaryDefault: DsLightColors.actionSecondaryDefault,
    actionSecondaryDisabled: DsLightColors.actionSecondaryDisabled,
    actionSecondaryHover: DsLightColors.actionSecondaryHover,
    actionSecondaryPressed: DsLightColors.actionSecondaryPressed,
    borderControl: DsLightColors.borderControl,
    borderDefault: DsLightColors.borderDefault,
    borderDisabled: DsLightColors.borderDisabled,
    borderFocus: DsLightColors.borderFocus,
    borderStrong: DsLightColors.borderStrong,
    borderSubtle: DsLightColors.borderSubtle,
    feedbackCautionBg: DsLightColors.feedbackCautionBg,
    feedbackCautionBorder: DsLightColors.feedbackCautionBorder,
    feedbackCautionText: DsLightColors.feedbackCautionText,
    feedbackInfoBg: DsLightColors.feedbackInfoBg,
    feedbackInfoBorder: DsLightColors.feedbackInfoBorder,
    feedbackInfoText: DsLightColors.feedbackInfoText,
    feedbackNegativeBg: DsLightColors.feedbackNegativeBg,
    feedbackNegativeBorder: DsLightColors.feedbackNegativeBorder,
    feedbackNegativeText: DsLightColors.feedbackNegativeText,
    feedbackPositiveBg: DsLightColors.feedbackPositiveBg,
    feedbackPositiveBorder: DsLightColors.feedbackPositiveBorder,
    feedbackPositiveText: DsLightColors.feedbackPositiveText,
    overlayScrim: DsLightColors.overlayScrim,
    surfaceDisabled: DsLightColors.surfaceDisabled,
    surfaceHover: DsLightColors.surfaceHover,
    surfaceInverse: DsLightColors.surfaceInverse,
    surfaceOverlay: DsLightColors.surfaceOverlay,
    surfacePage: DsLightColors.surfacePage,
    surfacePressed: DsLightColors.surfacePressed,
    surfaceRaised: DsLightColors.surfaceRaised,
    surfaceSelected: DsLightColors.surfaceSelected,
    surfaceSunken: DsLightColors.surfaceSunken,
    textCaution: DsLightColors.textCaution,
    textDisabled: DsLightColors.textDisabled,
    textInverse: DsLightColors.textInverse,
    textLink: DsLightColors.textLink,
    textLinkHover: DsLightColors.textLinkHover,
    textMuted: DsLightColors.textMuted,
    textNegative: DsLightColors.textNegative,
    textOnAction: DsLightColors.textOnAction,
    textPositive: DsLightColors.textPositive,
    textPrimary: DsLightColors.textPrimary,
    textSecondary: DsLightColors.textSecondary,
  );

  static const Palette dark = Palette._(
    actionDestructiveDefault: DsDarkColors.actionDestructiveDefault,
    actionDestructiveDisabled: DsDarkColors.actionDestructiveDisabled,
    actionDestructiveHover: DsDarkColors.actionDestructiveHover,
    actionDestructivePressed: DsDarkColors.actionDestructivePressed,
    actionPrimaryDefault: DsDarkColors.actionPrimaryDefault,
    actionPrimaryDisabled: DsDarkColors.actionPrimaryDisabled,
    actionPrimaryHover: DsDarkColors.actionPrimaryHover,
    actionPrimaryPressed: DsDarkColors.actionPrimaryPressed,
    actionSecondaryDefault: DsDarkColors.actionSecondaryDefault,
    actionSecondaryDisabled: DsDarkColors.actionSecondaryDisabled,
    actionSecondaryHover: DsDarkColors.actionSecondaryHover,
    actionSecondaryPressed: DsDarkColors.actionSecondaryPressed,
    borderControl: DsDarkColors.borderControl,
    borderDefault: DsDarkColors.borderDefault,
    borderDisabled: DsDarkColors.borderDisabled,
    borderFocus: DsDarkColors.borderFocus,
    borderStrong: DsDarkColors.borderStrong,
    borderSubtle: DsDarkColors.borderSubtle,
    feedbackCautionBg: DsDarkColors.feedbackCautionBg,
    feedbackCautionBorder: DsDarkColors.feedbackCautionBorder,
    feedbackCautionText: DsDarkColors.feedbackCautionText,
    feedbackInfoBg: DsDarkColors.feedbackInfoBg,
    feedbackInfoBorder: DsDarkColors.feedbackInfoBorder,
    feedbackInfoText: DsDarkColors.feedbackInfoText,
    feedbackNegativeBg: DsDarkColors.feedbackNegativeBg,
    feedbackNegativeBorder: DsDarkColors.feedbackNegativeBorder,
    feedbackNegativeText: DsDarkColors.feedbackNegativeText,
    feedbackPositiveBg: DsDarkColors.feedbackPositiveBg,
    feedbackPositiveBorder: DsDarkColors.feedbackPositiveBorder,
    feedbackPositiveText: DsDarkColors.feedbackPositiveText,
    overlayScrim: DsDarkColors.overlayScrim,
    surfaceDisabled: DsDarkColors.surfaceDisabled,
    surfaceHover: DsDarkColors.surfaceHover,
    surfaceInverse: DsDarkColors.surfaceInverse,
    surfaceOverlay: DsDarkColors.surfaceOverlay,
    surfacePage: DsDarkColors.surfacePage,
    surfacePressed: DsDarkColors.surfacePressed,
    surfaceRaised: DsDarkColors.surfaceRaised,
    surfaceSelected: DsDarkColors.surfaceSelected,
    surfaceSunken: DsDarkColors.surfaceSunken,
    textCaution: DsDarkColors.textCaution,
    textDisabled: DsDarkColors.textDisabled,
    textInverse: DsDarkColors.textInverse,
    textLink: DsDarkColors.textLink,
    textLinkHover: DsDarkColors.textLinkHover,
    textMuted: DsDarkColors.textMuted,
    textNegative: DsDarkColors.textNegative,
    textOnAction: DsDarkColors.textOnAction,
    textPositive: DsDarkColors.textPositive,
    textPrimary: DsDarkColors.textPrimary,
    textSecondary: DsDarkColors.textSecondary,
  );

  /// THE resolver: the palette of a brightness. No other file reads the light or dark colour classes.
  static Palette forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  /// The platform's brightness: from the [MediaQuery] when there is one, else from the platform dispatcher (an error widget can be built
  /// before any [MediaQuery] exists).
  static Palette forContext(BuildContext context) => forBrightness(
    MediaQuery.maybePlatformBrightnessOf(context) ??
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
  );

  static Palette of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<PaletteScope>();
    return scope?.palette ?? light;
  }
}

/// Provides a [Palette] to the tree below it.
class PaletteScope extends InheritedWidget {
  const PaletteScope({required this.palette, required super.child, super.key});

  final Palette palette;

  @override
  bool updateShouldNotify(PaletteScope oldWidget) =>
      palette != oldWidget.palette;
}
