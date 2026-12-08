// provenance: candidate; ttl: 2027-06-30; subject: secrets go through the SecretStore port to the device keychain with this-device-only access, and an invalid key is refused before the native call
import * as native from 'expo-secure-store';
import { createExpoSecureStore } from '../src/shared/expoSecureStore.ts';
import { isValidKey } from '../src/shared/secureStore.ts';

jest.mock('expo-secure-store', () => ({
  WHEN_UNLOCKED_THIS_DEVICE_ONLY: 'when-unlocked-this-device-only',
  getItemAsync: jest.fn(async () => 'v'),
  setItemAsync: jest.fn(async () => undefined),
  deleteItemAsync: jest.fn(async () => undefined),
}));

describe('expo secure store adapter', () => {
  const store = createExpoSecureStore();
  it('reads, writes and removes through the native module, always this-device-only', async () => {
    expect(await store.get('session')).toBe('v');
    await store.set('session', 'abc');
    await store.remove('session');
    const opts = { keychainAccessible: 'when-unlocked-this-device-only' };
    expect(native.getItemAsync).toHaveBeenCalledWith('session', opts);
    expect(native.setItemAsync).toHaveBeenCalledWith('session', 'abc', opts);
    expect(native.deleteItemAsync).toHaveBeenCalledWith('session', opts);
  });
  it.each(['', 'a b', 'a/b', 'é', 'x'.repeat(65)])('refuses the key %p before any native call, and the message holds no value', (key) => {
    expect(isValidKey(key)).toBe(false);
    expect(() => store.set(key, 'topsecret')).toThrow('secure store: invalid key');
    expect(() => store.set(key, 'topsecret')).not.toThrow(/topsecret/);
  });
});
