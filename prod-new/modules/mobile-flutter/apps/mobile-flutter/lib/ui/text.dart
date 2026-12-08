import 'package:flutter/widgets.dart';

import '../tokens/tokens.dart';
import 'palette.dart';

/// The text roles of the app, built from the tokens (the design system's named typography styles are composed of the same size, weight and
/// line-height tokens; the mapping is by hand and is not compared by the module check).
enum TextRole { heading, label, body }

class DsText extends StatelessWidget {
  const DsText(
    this.text, {
    this.role = TextRole.body,
    this.header = false,
    super.key,
  });

  final String text;
  final TextRole role;

  /// Marks the text as a heading for assistive technology.
  final bool header;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final style = switch (role) {
      TextRole.heading => TextStyle(
        color: p.textPrimary,
        fontSize: DsFontSize.n2xl,
        fontWeight: DsFontWeight.semibold,
        height: DsLineHeight.snug,
      ),
      TextRole.label => TextStyle(
        color: p.textSecondary,
        fontSize: DsFontSize.sm,
        fontWeight: DsFontWeight.medium,
        height: DsLineHeight.normal,
      ),
      TextRole.body => TextStyle(
        color: p.textPrimary,
        fontSize: DsFontSize.md,
        fontWeight: DsFontWeight.regular,
        height: DsLineHeight.normal,
      ),
    };
    return Semantics(
      header: header,
      child: Text(text, style: style),
    );
  }
}
