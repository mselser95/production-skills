import { WHEN_UNLOCKED_THIS_DEVICE_ONLY, deleteItemAsync, getItemAsync, setItemAsync } from 'expo-secure-store';
import { isValidKey } from './secureStore.ts';
import type { SecretStore } from './secureStore.ts';

/**
 * The device keychain (iOS) / keystore-backed encrypted preferences (Android) behind the `SecretStore` port. `WHEN_UNLOCKED_THIS_DEVICE_ONLY` (the strictest level that needs no passcode; the `AFTER_FIRST_UNLOCK` and `ALWAYS` levels are weaker or deprecated): readable only while the device is unlocked, and the item does not
 * leave the device in a backup or a device migration. A key that is not valid is refused before the native call, with a message that holds no value.
 */
function checked(key: string): string {
  if (!isValidKey(key)) throw new Error('secure store: invalid key');
  return key;
}

export function createExpoSecureStore(): SecretStore {
  const options = { keychainAccessible: WHEN_UNLOCKED_THIS_DEVICE_ONLY };
  return {
    get: (key) => getItemAsync(checked(key), options),
    set: (key, value) => setItemAsync(checked(key), value, options),
    remove: (key) => deleteItemAsync(checked(key), options),
  };
}
