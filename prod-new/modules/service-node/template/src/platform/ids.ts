// Satisfies the app's IdGenerator port structurally (platform never imports app).
import { randomUUID } from "node:crypto";

export class UuidGenerator {
  newId(): string {
    return randomUUID();
  }
}
