// WCAG 2.x contrast, computed from two colours the browser reported. Pure: the unit tests feed it numbers.

/** Channels 0-255 and alpha 0-1, as read from a canvas pixel. */
export interface Rgba {
  readonly r: number;
  readonly g: number;
  readonly b: number;
  readonly a: number;
}

/** `top` painted over an OPAQUE `under` (alpha of `under` is ignored: the caller ends the chain on the canvas colour). */
export function over(top: Rgba, under: Rgba): Rgba {
  const a = top.a;
  const mix = (t: number, u: number): number => Math.round(t * a + u * (1 - a));
  return { r: mix(top.r, under.r), g: mix(top.g, under.g), b: mix(top.b, under.b), a: 1 };
}

const lin = (c: number): number => {
  const s = c / 255;
  return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
};

export function luminance(c: Rgba): number {
  return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
}

/** The contrast ratio (1 to 21) of an indicator colour against the background it sits on (the indicator's own alpha is applied over it first). */
export function contrast(fg: Rgba, bg: Rgba): number {
  const f = luminance(over(fg, bg));
  const b = luminance(bg);
  const [hi, lo] = f > b ? [f, b] : [b, f];
  return (hi + 0.05) / (lo + 0.05);
}
