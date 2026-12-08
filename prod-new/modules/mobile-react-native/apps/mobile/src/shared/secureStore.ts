/**
 * THE PORT for anything secret the app must keep on the device (a session token, a refresh token). The slice has no sign-in, so nothing calls
 * it yet; it exists so that the first screen that needs a token has ONE place to put it, and that place is the operating system's keychain /
 * keystore (`expoSecureStore.ts`), never AsyncStorage, never a file, never a log. The guard refuses the storage libraries by name.
 */
export interface SecretStore {
  readonly get: (key: string) => Promise<string | null>;
  readonly set: (key: string, value: string) => Promise<void>;
  readonly remove: (key: string) => Promise<void>;
}

/** A key the keychain accepts: letters, digits, `.`, `-` and `_` only (expo-secure-store refuses anything else, at run time, on the device). */
const KEY = /^[A-Za-z0-9._-]{1,64}$/;

export function isValidKey(key: string): boolean {
  return KEY.test(key);
}
