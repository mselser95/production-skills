// Satisfies the app's Clock port structurally (platform never imports app).
export class SystemClock {
  now(): Date {
    return new Date();
  }
}
