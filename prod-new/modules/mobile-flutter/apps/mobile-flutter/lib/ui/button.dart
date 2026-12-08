import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../tokens/tokens.dart';
import 'palette.dart';
import 'platform_metrics.dart';
import 'spinner.dart';

/// One variant per `color.action.<name>` group of the design system.
enum ButtonVariant { primary, secondary, destructive }

/// One size per `controlHeight.<name>`.
enum ButtonSize { sm, md, lg, xl }

/// What assistive technology hears while a [Button] is busy. Flutter's semantics tree has no "busy" flag, so busy is the disabled state
/// plus this hint.
const String busyHint = 'Loading';

/// The design system's Button, ported (see the parity table in the module README). While [loading] the button reports DISABLED and the
/// [busyHint] to assistive technology, whatever the caller passes, and neither calls [onPressed] nor reacts to a key; it still takes focus.
/// With [onPressed] null (and not loading) it is disabled and not focusable. [leadingIcon] and [trailingIcon] are decorative and hidden
/// from assistive technology: the name comes from [label].
class Button extends StatefulWidget {
  const Button({
    required this.label,
    required this.onPressed,
    this.variant = ButtonVariant.primary,
    this.size = ButtonSize.md,
    this.loading = false,
    this.leadingIcon,
    this.trailingIcon,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final ButtonVariant variant;
  final ButtonSize size;
  final bool loading;
  final Widget? leadingIcon;
  final Widget? trailingIcon;

  @override
  State<Button> createState() => _ButtonState();
}

class _ButtonState extends State<Button> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  bool get _disabled => widget.onPressed == null && !widget.loading;
  bool get _active => widget.onPressed != null && !widget.loading;

  void _activate() {
    final callback = widget.onPressed;
    if (_active && callback != null) {
      callback();
    }
  }

  double get _height => switch (widget.size) {
    ButtonSize.sm => DsControlHeight.sm,
    ButtonSize.md => DsControlHeight.md,
    ButtonSize.lg => DsControlHeight.lg,
    ButtonSize.xl => DsControlHeight.xl,
  };

  double get _fontSize => switch (widget.size) {
    ButtonSize.sm => DsFontSize.sm,
    ButtonSize.md => DsFontSize.md,
    ButtonSize.lg => DsFontSize.lg,
    ButtonSize.xl => DsFontSize.xl,
  };

  double get _inline => switch (widget.size) {
    ButtonSize.sm => DsSpace.inlineSm,
    ButtonSize.md => DsSpace.inlineMd,
    ButtonSize.lg || ButtonSize.xl => DsSpace.inlineLg,
  };

  Color _background(Palette p) {
    if (_disabled || widget.loading) {
      return p.surfaceDisabled;
    }
    return switch (widget.variant) {
      ButtonVariant.primary =>
        _pressed
            ? p.actionPrimaryPressed
            : _hovered
            ? p.actionPrimaryHover
            : p.actionPrimaryDefault,
      ButtonVariant.secondary =>
        _pressed
            ? p.actionSecondaryPressed
            : _hovered
            ? p.actionSecondaryHover
            : p.actionSecondaryDefault,
      ButtonVariant.destructive =>
        _pressed
            ? p.actionDestructivePressed
            : _hovered
            ? p.actionDestructiveHover
            : p.actionDestructiveDefault,
    };
  }

  Color _foreground(Palette p) {
    if (_disabled || widget.loading) {
      return p.textDisabled;
    }
    return widget.variant == ButtonVariant.secondary
        ? p.textPrimary
        : p.textOnAction;
  }

  Color _border(Palette p) {
    if (_disabled || widget.loading) {
      return p.borderDisabled;
    }
    return widget.variant == ButtonVariant.secondary
        ? p.borderDefault
        : p.surfacePage.withValues(alpha: 0);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final foreground = _foreground(p);
    final hasLabel = widget.label.isNotEmpty;
    final hasLeading = widget.leadingIcon != null;
    final hasTrailing = widget.trailingIcon != null;
    // One rule: the button does not change size when it starts loading. The spinner takes the place of the icon (the leading one, or, with
    // no label and no leading icon, the trailing one): drawn over the slot, which keeps its size. A button with no icon to take over gets
    // the spinner beside the label, and is wider while it loads.
    final overLeading = widget.loading && hasLeading;
    final overTrailing =
        widget.loading && !hasLabel && !hasLeading && hasTrailing;
    final beside = widget.loading && !overLeading && !overTrailing;
    final spinner = Spinner(color: foreground);

    Widget slot(Widget icon, {required bool busy}) => ExcludeSemantics(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: Spinner.size,
          minHeight: Spinner.size,
        ),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Opacity(opacity: busy ? 0 : 1, child: icon),
            if (busy) spinner,
          ],
        ),
      ),
    );

    final children = <Widget>[
      if (beside) spinner,
      if (hasLeading) slot(widget.leadingIcon!, busy: overLeading),
      if (hasLabel)
        Flexible(
          child: Text(
            widget.label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: foreground,
              fontSize: _fontSize,
              fontWeight: DsFontWeight.medium,
              height: DsLineHeight.tight,
            ),
          ),
        ),
      if (hasTrailing) slot(widget.trailingIcon!, busy: overTrailing),
    ];
    final row = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        row.add(const SizedBox(width: DsSpace.inlineSm));
      }
      row.add(children[i]);
    }

    return Semantics(
      container: true,
      button: true,
      enabled: _active,
      label: hasLabel ? widget.label : null,
      hint: widget.loading ? busyHint : null,
      onTap: _active ? _activate : null,
      excludeSemantics: true,
      child: FocusableActionDetector(
        enabled: !_disabled,
        mouseCursor: _active
            ? SystemMouseCursors.click
            : (widget.loading
                  ? SystemMouseCursors.progress
                  : SystemMouseCursors.forbidden),
        onShowHoverHighlight: (bool v) => setState(() => _hovered = v),
        onShowFocusHighlight: (bool v) => setState(() => _focused = v),
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (ActivateIntent intent) {
              _activate();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _active
              ? (TapDownDetails _) => setState(() => _pressed = true)
              : null,
          onTapUp: (TapUpDetails _) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: _active ? _activate : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: minTapTarget,
              minWidth: minTapTarget,
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: _focused
                        ? p.borderFocus
                        : p.surfacePage.withValues(alpha: 0),
                    width: DsBorderWidth.medium,
                  ),
                  borderRadius: BorderRadius.circular(
                    DsRadius.md + DsBorderWidth.medium * 2,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(DsBorderWidth.medium),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: _height),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: _background(p),
                        border: Border.all(
                          color: _border(p),
                          width: DsBorderWidth.thin,
                        ),
                        borderRadius: BorderRadius.circular(DsRadius.md),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: _inline,
                          vertical: DsSpace.insetXs,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: row,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
