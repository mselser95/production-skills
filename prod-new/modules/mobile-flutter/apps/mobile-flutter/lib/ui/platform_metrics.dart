/// The smallest touch target a platform's accessibility guidance accepts, in logical pixels: Android asks for 48, iOS for 44. It is a
/// PLATFORM minimum, not a design token (the design system's control heights are 32-56 and are for a pointer), so it lives here and not in
/// tokens.dart. This is the one numeric size that the raw-metric rule allows outside the tokens, and only in this file.
const double minTapTarget = 48.0;
